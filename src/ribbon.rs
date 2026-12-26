//! Pure-Rust ribbon mesh generator for sampled 3D centerlines.
//!
//! Generates a triangle grid with Godot-compatible clockwise front-face winding
//! (viewed from above), upward-facing surface normals, Godot-format tangents
//! whose `+U` axis follows `-side` and whose reconstructed binormal follows
//! `-V` upstream, and UV coordinates where `u = 0` lies on the `forward × UP`
//! side, `u = 1` lies on the opposite side, and `v` progresses from `0.0` to
//! `steps` along the rows.

/// Maximum number of centerline rows accepted by [`build`].
pub(crate) const MAX_ROWS: usize = 1_000_000;

/// Maximum number of width subdivisions (`columns`) accepted by [`build`].
pub(crate) const MAX_COLUMNS: usize = 4_096;

/// Maximum total vertex count accepted by [`build`] (also guarantees all
/// vertex, tangent, and triangle indices fit comfortably inside `i32`).
pub(crate) const MAX_VERTICES: usize = 2_000_000;

/// Maximum absolute coordinate, half-width, or UV step magnitude accepted by [`build`].
pub(crate) const MAX_COORD: f32 = 1.0e7;

/// Minimum half-width accepted by [`build`].
const MIN_HALF_WIDTH: f32 = 1.0e-6;

/// Minimum 3D segment length between consecutive centerline points.
const MIN_SEGMENT_LEN: f64 = 1.0e-6;

/// Minimum ratio of horizontal length to total length for a non-vertical
/// segment or tangent (`forward × UP` must remain well-defined).
const MIN_HORIZONTAL_RATIO: f64 = 1.0e-4;

/// Minimum length of the sum of adjacent unit segment directions before a turn
/// is considered a degenerate 180-degree reversal.
const MIN_TURN_SUM_LEN: f64 = 1.0e-4;

/// Generated ribbon mesh buffers ready for upload to a 3D renderer.
#[derive(Debug, Clone, PartialEq)]
pub struct Ribbon {
    pub vertices: Vec<[f32; 3]>,
    pub normals: Vec<[f32; 3]>,
    /// Godot-format vertex tangents `[tx, ty, tz, sign]` where `xyz` points
    /// along `+U` (`-side`) and `cross(normal, tangent.xyz) * sign` points
    /// along `-V` upstream.
    pub tangents: Vec<[f32; 4]>,
    pub uvs: Vec<[f32; 2]>,
    pub uv2s: Option<Vec<[f32; 2]>>,
    pub indices: Vec<i32>,
}

#[derive(Debug, Clone, Copy)]
pub(crate) struct Vec3 {
    pub(crate) x: f64,
    pub(crate) y: f64,
    pub(crate) z: f64,
}

impl Vec3 {
    #[inline]
    pub(crate) fn from_f32(p: [f32; 3]) -> Self {
        Self {
            x: f64::from(p[0]),
            y: f64::from(p[1]),
            z: f64::from(p[2]),
        }
    }

    #[inline]
    pub(crate) fn add(self, other: Self) -> Self {
        Self {
            x: self.x + other.x,
            y: self.y + other.y,
            z: self.z + other.z,
        }
    }

    #[inline]
    pub(crate) fn sub(self, other: Self) -> Self {
        Self {
            x: self.x - other.x,
            y: self.y - other.y,
            z: self.z - other.z,
        }
    }

    #[inline]
    pub(crate) fn scale(self, s: f64) -> Self {
        Self {
            x: self.x * s,
            y: self.y * s,
            z: self.z * s,
        }
    }

    #[inline]
    pub(crate) fn length(self) -> f64 {
        (self.x * self.x + self.y * self.y + self.z * self.z).sqrt()
    }

    #[inline]
    pub(crate) fn horiz_length(self) -> f64 {
        self.x.hypot(self.z)
    }

    #[inline]
    pub(crate) fn cross(self, other: Self) -> Self {
        Self {
            x: self.y * other.z - self.z * other.y,
            y: self.z * other.x - self.x * other.z,
            z: self.x * other.y - self.y * other.x,
        }
    }

    #[inline]
    pub(crate) fn to_f32(self) -> [f32; 3] {
        [
            clean_zero(self.x as f32),
            clean_zero(self.y as f32),
            clean_zero(self.z as f32),
        ]
    }
}

#[inline]
pub(crate) fn clean_zero(v: f32) -> f32 {
    if v == 0.0 { 0.0 } else { v }
}

pub(crate) struct CenterlineFrames {
    pub(crate) sides: Vec<Vec3>,
    pub(crate) normals: Vec<[f32; 3]>,
    pub(crate) tangents: Vec<[f32; 4]>,
    pub(crate) cum_len: Vec<f64>,
    pub(crate) total_len: f64,
}

/// Validates mesh output buffer dimensions against hard caps and `i32`/`usize`
/// overflows, returning `(verts_per_row, vertex_count, index_count)`.
pub(crate) fn check_output_caps(
    emitted_rows: usize,
    quad_rows: usize,
    columns: usize,
) -> Result<(usize, usize, usize), &'static str> {
    let verts_per_row = columns
        .checked_add(1)
        .ok_or("columns overflows vertex stride")?;
    let vertex_count = emitted_rows
        .checked_mul(verts_per_row)
        .ok_or("mesh dimensions overflow vertex count")?;
    if vertex_count > MAX_VERTICES || vertex_count > i32::MAX as usize {
        return Err("mesh vertex count exceeds maximum supported size");
    }
    let tangent_floats = vertex_count
        .checked_mul(4)
        .ok_or("mesh dimensions overflow tangent buffer")?;
    if tangent_floats > i32::MAX as usize {
        return Err("mesh tangent buffer exceeds i32 limit");
    }

    let quad_count = quad_rows
        .checked_mul(columns)
        .ok_or("mesh dimensions overflow quad count")?;
    let index_count = quad_count
        .checked_mul(6)
        .ok_or("mesh dimensions overflow index count")?;
    if index_count > i32::MAX as usize {
        return Err("mesh index count exceeds i32 limit");
    }

    Ok((verts_per_row, vertex_count, index_count))
}

/// Validates centerline coordinates and half-widths and computes per-row frames
/// (`side`, upward `normal`, Godot `tangent`, and cumulative arc lengths).
pub(crate) fn compute_frames(
    points: &[[f32; 3]],
    half_widths: &[f32],
) -> Result<CenterlineFrames, &'static str> {
    let rows = points.len();
    let quad_rows = rows - 1;

    let mut max_coord_scale = 1.0_f64;
    for (p, &hw) in points.iter().zip(half_widths.iter()) {
        for &c in p {
            if !c.is_finite() {
                return Err("points must contain only finite coordinates");
            }
            if c.abs() > MAX_COORD {
                return Err("point coordinate exceeds maximum supported magnitude");
            }
            let abs_c = f64::from(c.abs());
            if abs_c > max_coord_scale {
                max_coord_scale = abs_c;
            }
        }
        if !hw.is_finite() || hw <= 0.0 {
            return Err("half_widths must be finite and positive");
        }
        if hw < MIN_HALF_WIDTH {
            return Err("half_width is too small and produces degenerate geometry");
        }
        if hw > MAX_COORD {
            return Err("half_width exceeds maximum supported magnitude");
        }
    }

    // Compute unit segment directions and cumulative arc lengths.
    let mut seg_dirs = Vec::with_capacity(quad_rows);
    let mut cum_len = Vec::with_capacity(rows);
    cum_len.push(0.0_f64);

    let mut total_len = 0.0_f64;
    let mut min_seg_len = f64::INFINITY;

    for i in 0..quad_rows {
        let p0 = Vec3::from_f32(points[i]);
        let p1 = Vec3::from_f32(points[i + 1]);
        let delta = p1.sub(p0);
        let len = delta.length();
        if !len.is_finite() || len < MIN_SEGMENT_LEN {
            return Err("degenerate zero-length segment between consecutive points");
        }
        let horiz = delta.horiz_length();
        if horiz < len * MIN_HORIZONTAL_RATIO {
            return Err("degenerate vertical segment has undefined horizontal side axis");
        }
        if len < min_seg_len {
            min_seg_len = len;
        }
        total_len += len;
        cum_len.push(total_len);
        seg_dirs.push(delta.scale(1.0 / len));
    }

    if !total_len.is_finite() || total_len < MIN_SEGMENT_LEN {
        return Err("degenerate centerline with zero total length");
    }

    // Detect closed loops with repeated (or floating-point coincident) endpoint.
    let first_pt = Vec3::from_f32(points[0]);
    let last_pt = Vec3::from_f32(points[rows - 1]);
    let end_dist = last_pt.sub(first_pt).length();
    let closed_tol = (1.0e-5_f64 * max_coord_scale)
        .max(1.0e-5_f64)
        .min(0.25 * min_seg_len);
    let is_closed = end_dist <= closed_tol;
    if is_closed && rows < 4 {
        return Err(
            "closed loop requires at least 4 points (3 unique vertices plus repeated endpoint)",
        );
    }

    // Compute per-row horizontal side vectors (`forward × UP`), upward normals,
    // and Godot-format tangents (`-side`, binormal sign `+1.0`).
    let mut sides = Vec::with_capacity(rows);
    let mut normals = Vec::with_capacity(rows);
    let mut tangents = Vec::with_capacity(rows);

    for i in 0..rows {
        let raw_forward = if is_closed && (i == 0 || i == rows - 1) {
            seg_dirs[quad_rows - 1].add(seg_dirs[0])
        } else if i == 0 {
            seg_dirs[0]
        } else if i == rows - 1 {
            seg_dirs[quad_rows - 1]
        } else {
            seg_dirs[i - 1].add(seg_dirs[i])
        };

        let fwd_len = raw_forward.length();
        if !fwd_len.is_finite() || fwd_len < MIN_TURN_SUM_LEN {
            return Err("degenerate hairpin reversal along centerline");
        }
        let forward = raw_forward.scale(1.0 / fwd_len);

        // `forward × UP` for UP = (0, 1, 0) is `(-forward.z, 0, forward.x)`.
        let horiz = forward.horiz_length();
        if horiz < MIN_HORIZONTAL_RATIO {
            return Err("degenerate vertical tangent has undefined side axis");
        }
        let side = Vec3 {
            x: -forward.z / horiz,
            y: 0.0,
            z: forward.x / horiz,
        };

        // `side × forward` is perpendicular to the ribbon surface and always has
        // positive `y` (exact `[0, 1, 0]` on flat rows, tilted up on slopes).
        let raw_normal = side.cross(forward);
        let normal_len = raw_normal.length();
        if !normal_len.is_finite() || normal_len < MIN_HORIZONTAL_RATIO || raw_normal.y <= 0.0 {
            return Err("degenerate surface normal along centerline");
        }
        let normal = raw_normal.scale(1.0 / normal_len);

        // `+U` runs from `+hw * side` (`u = 0`) to `-hw * side` (`u = 1`).
        // Match PlaneMesh: the reconstructed binormal points along decreasing V.
        let tangent = [
            clean_zero((-side.x) as f32),
            0.0_f32,
            clean_zero((-side.z) as f32),
            1.0_f32,
        ];

        sides.push(side);
        normals.push(normal.to_f32());
        tangents.push(tangent);
    }

    Ok(CenterlineFrames {
        sides,
        normals,
        tangents,
        cum_len,
        total_len,
    })
}

#[inline]
pub(crate) fn push_row_vertices(
    points: &[[f32; 3]],
    half_widths: &[f32],
    frames: &CenterlineFrames,
    row: usize,
    columns: usize,
    steps: f32,
    vertices: &mut Vec<[f32; 3]>,
    normals: &mut Vec<[f32; 3]>,
    tangents: &mut Vec<[f32; 4]>,
    uvs: &mut Vec<[f32; 2]>,
) {
    let rows = points.len();
    let cols_f64 = columns as f64;
    let center = Vec3::from_f32(points[row]);
    let side = frames.sides[row];
    let normal = frames.normals[row];
    let tangent = frames.tangents[row];
    let hw = f64::from(half_widths[row]);

    let v = if row == 0 {
        0.0_f32
    } else if row == rows - 1 {
        steps
    } else {
        clean_zero(((frames.cum_len[row] / frames.total_len) * f64::from(steps)) as f32)
    };

    for c in 0..=columns {
        let u = if c == 0 {
            0.0_f32
        } else if c == columns {
            1.0_f32
        } else {
            clean_zero((c as f64 / cols_f64) as f32)
        };

        // `c = 0` (`u = 0`) is at `+hw * side` (`forward × UP` side);
        // `c = columns` (`u = 1`) is at `-hw * side` (opposite side).
        let lateral = ((columns as f64 - 2.0 * c as f64) / cols_f64) * hw;
        let pos = center.add(side.scale(lateral));

        vertices.push(pos.to_f32());
        normals.push(normal);
        tangents.push(tangent);
        uvs.push([u, v]);
    }
}

/// Appends Godot clockwise front-face triangle indices (viewed from above)
/// connecting emitted rows `row_a` and `row_b`.
///
/// For each quad between `row_a` and `row_b`, columns `c` and `c + 1`:
///   `a = (row_a, c)`       `[+side, back]`
///   `b = (row_a, c + 1)`   `[-side, back]`
///   `c_idx = (row_b, c)`   `[+side, forward]`
///   `d = (row_b, c + 1)`   `[-side, forward]`
/// Triangles `(a, b, c_idx)` and `(b, d, c_idx)` wind clockwise from `+Y`,
/// matching Godot's `(p2 - p0) × (p1 - p0)` upward front-face normal.
#[inline]
pub(crate) fn push_quad_row_indices(
    indices: &mut Vec<i32>,
    row_a: usize,
    row_b: usize,
    columns: usize,
    verts_per_row: usize,
) {
    let row_start = row_a * verts_per_row;
    let next_row_start = row_b * verts_per_row;
    for c in 0..columns {
        let a = (row_start + c) as i32;
        let b = (row_start + c + 1) as i32;
        let c_idx = (next_row_start + c) as i32;
        let d = (next_row_start + c + 1) as i32;
        indices.extend_from_slice(&[a, b, c_idx, b, d, c_idx]);
    }
}

/// Builds a ribbon mesh along a sampled 3D centerline.
///
/// - `points`: ordered centerline samples (`len >= 2`). If the first and last
///   points coincide (within floating-point closure tolerance) and `len >= 4`,
///   the centerline is treated as a closed loop so the seam shares a smooth
///   tangent, side axis, and normal while preserving distinct seam UVs
///   (`v = 0.0` at row `0` and `v = steps` at the final row).
/// - `half_widths`: half-width at each centerline row (`len == points.len()`,
///   strictly positive and finite).
/// - `columns`: number of quad subdivisions across the ribbon width (`>= 1`),
///   producing `columns + 1` vertices per row.
/// - `steps`: positive finite UV `y` span from row `0` (`0.0`) to the final
///   row (`steps`), parameterized by centerline arc length.
pub fn build(
    points: &[[f32; 3]],
    half_widths: &[f32],
    columns: usize,
    steps: f32,
) -> Result<Ribbon, &'static str> {
    let rows = points.len();
    if rows < 2 {
        return Err("points must contain at least 2 samples");
    }
    if rows != half_widths.len() {
        return Err("points and half_widths must have the same length");
    }
    if columns == 0 {
        return Err("columns must be at least 1");
    }
    if !steps.is_finite() || steps <= 0.0 {
        return Err("steps must be finite and positive");
    }
    if steps > MAX_COORD {
        return Err("steps exceeds maximum supported magnitude");
    }
    if rows > MAX_ROWS {
        return Err("point count exceeds maximum supported size");
    }
    if columns > MAX_COLUMNS {
        return Err("columns exceeds maximum supported size");
    }

    let quad_rows = rows - 1;
    let (verts_per_row, vertex_count, index_count) = check_output_caps(rows, quad_rows, columns)?;
    let frames = compute_frames(points, half_widths)?;

    let mut vertices = Vec::with_capacity(vertex_count);
    let mut normals = Vec::with_capacity(vertex_count);
    let mut tangents = Vec::with_capacity(vertex_count);
    let mut uvs = Vec::with_capacity(vertex_count);

    for r in 0..rows {
        push_row_vertices(
            points,
            half_widths,
            &frames,
            r,
            columns,
            steps,
            &mut vertices,
            &mut normals,
            &mut tangents,
            &mut uvs,
        );
    }

    let mut indices = Vec::with_capacity(index_count);
    for r in 0..quad_rows {
        push_quad_row_indices(&mut indices, r, r + 1, columns, verts_per_row);
    }

    Ok(Ribbon {
        vertices,
        normals,
        tangents,
        uvs,
        uv2s: None,
        indices,
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::f32::consts::TAU;

    pub(crate) fn sub3(a: [f32; 3], b: [f32; 3]) -> [f32; 3] {
        [a[0] - b[0], a[1] - b[1], a[2] - b[2]]
    }

    pub(crate) fn cross3(a: [f32; 3], b: [f32; 3]) -> [f32; 3] {
        [
            a[1] * b[2] - a[2] * b[1],
            a[2] * b[0] - a[0] * b[2],
            a[0] * b[1] - a[1] * b[0],
        ]
    }

    pub(crate) fn dot3(a: [f32; 3], b: [f32; 3]) -> f32 {
        a[0] * b[0] + a[1] * b[1] + a[2] * b[2]
    }

    pub(crate) fn len3(v: [f32; 3]) -> f32 {
        dot3(v, v).sqrt()
    }

    pub(crate) fn scale3(v: [f32; 3], s: f32) -> [f32; 3] {
        [v[0] * s, v[1] * s, v[2] * s]
    }

    /// Godot shader binormal reconstruction: `cross(NORMAL, TANGENT.xyz) * TANGENT.w`.
    pub(crate) fn godot_binormal(normal: [f32; 3], tangent: [f32; 4]) -> [f32; 3] {
        scale3(
            cross3(normal, [tangent[0], tangent[1], tangent[2]]),
            tangent[3],
        )
    }

    /// Godot CW front-face normal for triangle `(p0, p1, p2)` is `(p2 - p0) × (p1 - p0)`.
    fn godot_cw_face_normal(p0: [f32; 3], p1: [f32; 3], p2: [f32; 3]) -> [f32; 3] {
        cross3(sub3(p2, p0), sub3(p1, p0))
    }

    pub(crate) fn assert_all_triangles_cw_from_above(ribbon: &Ribbon) {
        assert_eq!(ribbon.indices.len() % 3, 0);
        assert_eq!(ribbon.vertices.len(), ribbon.normals.len());
        assert_eq!(ribbon.vertices.len(), ribbon.tangents.len());
        assert_eq!(ribbon.vertices.len(), ribbon.uvs.len());
        if let Some(uv2s) = &ribbon.uv2s {
            assert_eq!(ribbon.vertices.len(), uv2s.len());
        }

        for (i, (&n, &t)) in ribbon
            .normals
            .iter()
            .zip(ribbon.tangents.iter())
            .enumerate()
        {
            let t3 = [t[0], t[1], t[2]];
            assert!(
                (len3(t3) - 1.0).abs() < 1e-4,
                "vertex {i} tangent not unit length: {t:?}"
            );
            assert_eq!(
                t[1], 0.0,
                "vertex {i} tangent must remain horizontal: {t:?}"
            );
            assert_eq!(t[3], 1.0, "vertex {i} tangent sign must be 1.0: {t:?}");
            assert!(
                dot3(n, t3).abs() < 1e-4,
                "vertex {i} tangent {t3:?} not orthogonal to normal {n:?}"
            );
            let b = godot_binormal(n, t);
            assert!(
                (len3(b) - 1.0).abs() < 1e-4,
                "vertex {i} Godot binormal not unit length: {b:?}"
            );
            assert!(
                dot3(b, n).abs() < 1e-4 && dot3(b, t3).abs() < 1e-4,
                "vertex {i} TBN basis not orthonormal"
            );
        }

        for tri in ribbon.indices.chunks_exact(3) {
            let i0 = usize::try_from(tri[0]).expect("negative vertex index");
            let i1 = usize::try_from(tri[1]).expect("negative vertex index");
            let i2 = usize::try_from(tri[2]).expect("negative vertex index");
            let p0 = ribbon.vertices[i0];
            let p1 = ribbon.vertices[i1];
            let p2 = ribbon.vertices[i2];

            let fn_raw = godot_cw_face_normal(p0, p1, p2);
            let fn_len = len3(fn_raw);
            assert!(fn_len > 1e-6, "degenerate triangle area: {fn_raw:?}");
            assert!(
                fn_raw[1] > 0.0,
                "triangle is not Godot CW front-facing from above: normal={fn_raw:?}"
            );

            let fn_unit = [fn_raw[0] / fn_len, fn_raw[1] / fn_len, fn_raw[2] / fn_len];
            for &idx in &[i0, i1, i2] {
                let vn = ribbon.normals[idx];
                assert!(
                    (len3(vn) - 1.0).abs() < 1e-4,
                    "vertex normal not unit length: {vn:?}"
                );
                assert!(vn[1] > 0.0, "vertex normal not pointing up: {vn:?}");
                assert!(
                    dot3(fn_unit, vn) > 0.9,
                    "vertex normal {vn:?} disagrees with CW face normal {fn_unit:?}"
                );
            }
        }
    }

    #[test]
    fn variable_widths_columns_and_uvs() {
        let points = [
            [0.0, 0.0, 0.0],
            [0.0, 0.0, -5.0],
            [0.0, 0.0, -10.0],
            [0.0, 0.0, -15.0],
        ];
        let half_widths = [2.0, 5.5, 3.25, 8.0];
        let columns = 4;
        let steps = 6.0;

        let ribbon = build(&points, &half_widths, columns, steps).expect("valid ribbon");
        assert_eq!(ribbon.vertices.len(), 4 * (columns + 1));
        assert_eq!(ribbon.normals.len(), 4 * (columns + 1));
        assert_eq!(ribbon.tangents.len(), 4 * (columns + 1));
        assert_eq!(ribbon.uvs.len(), 4 * (columns + 1));
        assert!(ribbon.uv2s.is_none());
        assert_eq!(ribbon.indices.len(), 3 * columns * 6);

        let stride = columns + 1;
        for r in 0..points.len() {
            let left_u0 = ribbon.vertices[r * stride];
            let right_u1 = ribbon.vertices[r * stride + columns];
            let mid = ribbon.vertices[r * stride + columns / 2];

            // Forward is -Z, so `forward × UP` is +X.
            // UV x=0 must lie at +half_width on +X, UV x=1 at -half_width on -X.
            let hw = half_widths[r];
            assert!((left_u0[0] - hw).abs() < 1e-5);
            assert!((right_u1[0] + hw).abs() < 1e-5);
            assert!((mid[0] - points[r][0]).abs() < 1e-5);
            assert!((len3(sub3(left_u0, right_u1)) - 2.0 * hw).abs() < 1e-4);

            let expected_v = (r as f32 / 3.0) * steps;
            for c in 0..=columns {
                let idx = r * stride + c;
                let expected_u = c as f32 / columns as f32;
                assert!((ribbon.uvs[idx][0] - expected_u).abs() < 1e-6);
                assert!((ribbon.uvs[idx][1] - expected_v).abs() < 1e-5);
                assert_eq!(ribbon.normals[idx], [0.0, 1.0, 0.0]);
                assert_eq!(ribbon.tangents[idx], [-1.0, 0.0, 0.0, 1.0]);
                assert_eq!(
                    godot_binormal(ribbon.normals[idx], ribbon.tangents[idx]),
                    [0.0, 0.0, 1.0]
                );
            }
        }

        assert_all_triangles_cw_from_above(&ribbon);
    }

    #[test]
    fn winding_tangents_and_uv_side_across_cardinal_and_diagonal_headings() {
        let headings = [
            [0.0_f32, 0.0, -1.0],
            [0.0, 0.0, 1.0],
            [1.0, 0.0, 0.0],
            [-1.0, 0.0, 0.0],
            [0.6, 0.0, -0.8],
            [-0.8, 0.0, 0.6],
        ];
        let up = [0.0_f32, 1.0, 0.0];

        for fwd in headings {
            let p0 = [0.0, 2.0, 0.0];
            let p1 = [fwd[0] * 10.0, 2.0, fwd[2] * 10.0];
            let p2 = [fwd[0] * 20.0, 2.0, fwd[2] * 20.0];
            let hw = 3.5;

            let ribbon = build(&[p0, p1, p2], &[hw, hw, hw], 2, 4.0).expect("valid heading");
            assert_all_triangles_cw_from_above(&ribbon);

            // Check `u = 0` is on `forward × UP` side and `u = 1` is opposite.
            let expected_side = cross3(fwd, up);
            let side_len = len3(expected_side);
            let expected_side = [
                expected_side[0] / side_len,
                expected_side[1] / side_len,
                expected_side[2] / side_len,
            ];

            let v_u0 = ribbon.vertices[0];
            let v_u1 = ribbon.vertices[2];
            assert!((ribbon.uvs[0][0] - 0.0).abs() < 1e-6);
            assert!((ribbon.uvs[2][0] - 1.0).abs() < 1e-6);

            let offset_u0 = sub3(v_u0, p0);
            let offset_u1 = sub3(v_u1, p0);
            assert!((dot3(offset_u0, expected_side) - hw).abs() < 1e-4);
            assert!((dot3(offset_u1, expected_side) + hw).abs() < 1e-4);

            // Tangent points along `+U` (`-side`), and Godot binormal points along `-V` (`-fwd`).
            let fwd_len = len3(fwd);
            let expected_fwd = [fwd[0] / fwd_len, fwd[1] / fwd_len, fwd[2] / fwd_len];
            for (&n, &t) in ribbon.normals.iter().zip(ribbon.tangents.iter()) {
                assert!((t[0] + expected_side[0]).abs() < 1e-5);
                assert_eq!(t[1], 0.0);
                assert!((t[2] + expected_side[2]).abs() < 1e-5);
                assert_eq!(t[3], 1.0);

                let b = godot_binormal(n, t);
                assert!((b[0] + expected_fwd[0]).abs() < 1e-5);
                assert!((b[1] + expected_fwd[1]).abs() < 1e-5);
                assert!((b[2] + expected_fwd[2]).abs() < 1e-5);
            }
        }
    }

    #[test]
    fn sloped_ribbons_preserve_level_banks_normals_and_upstream_binormals() {
        // Downhill slope along -Z and uphill slope along +X.
        let cases = [
            (
                vec![[0.0, 12.0, 0.0], [0.0, 6.0, -8.0], [0.0, 0.0, -16.0]],
                [0.0_f32, 0.8, -0.6],
                [-1.0_f32, 0.0, 0.0, 1.0],
                [0.0_f32, 0.6, 0.8],
            ),
            (
                vec![[0.0, 0.0, 0.0], [8.0, 6.0, 0.0], [16.0, 12.0, 0.0]],
                [-0.6_f32, 0.8, 0.0],
                [0.0_f32, 0.0, -1.0, 1.0],
                [-0.8_f32, -0.6, 0.0],
            ),
        ];

        for (points, expected_normal, expected_tangent, expected_binormal) in cases {
            let half_widths = [4.0, 5.0, 6.0];
            let columns = 3;
            let ribbon = build(&points, &half_widths, columns, 5.0).expect("valid sloped ribbon");
            assert_all_triangles_cw_from_above(&ribbon);

            let stride = columns + 1;
            for r in 0..points.len() {
                let first = ribbon.vertices[r * stride];
                let last = ribbon.vertices[r * stride + columns];
                // Banks remain horizontal at the centerline row elevation.
                assert!((first[1] - points[r][1]).abs() < 1e-5);
                assert!((last[1] - points[r][1]).abs() < 1e-5);
                assert!((len3(sub3(first, last)) - 2.0 * half_widths[r]).abs() < 1e-4);

                for c in 0..=columns {
                    let idx = r * stride + c;
                    let n = ribbon.normals[idx];
                    let t = ribbon.tangents[idx];
                    let b = godot_binormal(n, t);
                    assert!((n[0] - expected_normal[0]).abs() < 1e-4);
                    assert!((n[1] - expected_normal[1]).abs() < 1e-4);
                    assert!((n[2] - expected_normal[2]).abs() < 1e-4);
                    assert!((t[0] - expected_tangent[0]).abs() < 1e-4);
                    assert!((t[1] - expected_tangent[1]).abs() < 1e-4);
                    assert!((t[2] - expected_tangent[2]).abs() < 1e-4);
                    assert_eq!(t[3], expected_tangent[3]);
                    assert!((b[0] - expected_binormal[0]).abs() < 1e-4);
                    assert!((b[1] - expected_binormal[1]).abs() < 1e-4);
                    assert!((b[2] - expected_binormal[2]).abs() < 1e-4);
                }
            }
        }
    }

    #[test]
    fn non_uniform_rows_parameterize_uv_y_by_arc_length() {
        let points = [[0.0, 0.0, 0.0], [0.0, 0.0, -2.0], [0.0, 0.0, -10.0]];
        let half_widths = [1.0, 1.0, 1.0];
        let ribbon = build(&points, &half_widths, 1, 10.0).expect("valid ribbon");

        assert_eq!(ribbon.uvs[0][1], 0.0);
        assert!((ribbon.uvs[2][1] - 2.0).abs() < 1e-5);
        assert_eq!(ribbon.uvs[4][1], 10.0);
    }

    #[test]
    fn circular_moat_171_radius_43_half_width() {
        let radius = 171.0_f32;
        let half_width = 43.0_f32;
        let inner_radius = radius - half_width; // 128.0
        let outer_radius = radius + half_width; // 214.0
        let segments = 64_usize;
        let columns = 4_usize;
        let steps = 16.0_f32;

        // Test both CW (+angle) and CCW (-angle) loops, and both exact repeated
        // endpoint and `TAU.sin()` floating-point repeated endpoint.
        for &(sign, exact_repeat) in &[
            (1.0_f32, true),
            (-1.0_f32, true),
            (1.0_f32, false),
            (-1.0_f32, false),
        ] {
            let mut points = Vec::with_capacity(segments + 1);
            for i in 0..=segments {
                if exact_repeat && i == segments {
                    points.push(points[0]);
                } else {
                    let angle = sign * TAU * (i as f32) / (segments as f32);
                    points.push([radius * angle.cos(), 0.0, radius * angle.sin()]);
                }
            }
            let half_widths = vec![half_width; points.len()];

            let ribbon = build(&points, &half_widths, columns, steps).expect("valid circular moat");
            let stride = columns + 1;

            assert_eq!(ribbon.vertices.len(), (segments + 1) * stride);
            assert_eq!(ribbon.normals.len(), (segments + 1) * stride);
            assert_eq!(ribbon.tangents.len(), (segments + 1) * stride);
            assert_eq!(ribbon.uvs.len(), (segments + 1) * stride);
            assert!(ribbon.uv2s.is_none());
            assert_eq!(ribbon.indices.len(), segments * columns * 6);

            // Verify every row's inner, center, and outer radii plus total width.
            for r in 0..=segments {
                let v_u0 = ribbon.vertices[r * stride];
                let v_mid = ribbon.vertices[r * stride + columns / 2];
                let v_u1 = ribbon.vertices[r * stride + columns];

                let r_u0 = v_u0[0].hypot(v_u0[2]);
                let r_mid = v_mid[0].hypot(v_mid[2]);
                let r_u1 = v_u1[0].hypot(v_u1[2]);

                // For +angle (CW from above), `forward × UP` points inward -> u=0 is inner.
                // For -angle (CCW from above), `forward × UP` points outward -> u=0 is outer.
                let (expected_u0_r, expected_u1_r) = if sign > 0.0 {
                    (inner_radius, outer_radius)
                } else {
                    (outer_radius, inner_radius)
                };

                assert!(
                    (r_u0 - expected_u0_r).abs() < 1e-3,
                    "row {r} u=0 radius {r_u0} != {expected_u0_r}"
                );
                assert!(
                    (r_mid - radius).abs() < 1e-3,
                    "row {r} center radius {r_mid} != {radius}"
                );
                assert!(
                    (r_u1 - expected_u1_r).abs() < 1e-3,
                    "row {r} u=1 radius {r_u1} != {expected_u1_r}"
                );
                assert!(
                    (len3(sub3(v_u0, v_u1)) - 2.0 * half_width).abs() < 1e-3,
                    "row {r} width mismatch"
                );
            }

            // Seam closure: row 0 and final row share tangent, side, and normal.
            let seam_tol = if exact_repeat { 0.0 } else { 1e-3 };
            for c in 0..=columns {
                let v_first = ribbon.vertices[c];
                let v_last = ribbon.vertices[segments * stride + c];
                assert!(
                    len3(sub3(v_first, v_last)) <= seam_tol,
                    "seam gap at col {c}: {v_first:?} vs {v_last:?}"
                );
                assert_eq!(ribbon.normals[c], [0.0, 1.0, 0.0]);
                assert_eq!(ribbon.normals[segments * stride + c], [0.0, 1.0, 0.0]);
                assert_eq!(ribbon.tangents[c], ribbon.tangents[segments * stride + c]);
                assert_eq!(ribbon.uvs[c][1], 0.0);
                assert_eq!(ribbon.uvs[segments * stride + c][1], steps);
            }

            assert_all_triangles_cw_from_above(&ribbon);
        }
    }

    #[test]
    fn rejects_invalid_degenerate_and_huge_inputs() {
        let valid_pts = [[0.0, 0.0, 0.0], [0.0, 0.0, -10.0]];
        let valid_hw = [2.0, 2.0];

        // Too few points / mismatched lengths / invalid columns / invalid steps.
        assert!(build(&[], &[], 1, 1.0).is_err());
        assert!(build(&[[0.0, 0.0, 0.0]], &[1.0], 1, 1.0).is_err());
        assert!(build(&valid_pts, &[2.0], 1, 1.0).is_err());
        assert!(build(&valid_pts, &valid_hw, 0, 1.0).is_err());
        assert!(build(&valid_pts, &valid_hw, 1, 0.0).is_err());
        assert!(build(&valid_pts, &valid_hw, 1, -2.0).is_err());
        assert!(build(&valid_pts, &valid_hw, 1, f32::NAN).is_err());
        assert!(build(&valid_pts, &valid_hw, 1, f32::INFINITY).is_err());

        // Invalid half-widths.
        assert!(build(&valid_pts, &[0.0, 2.0], 1, 1.0).is_err());
        assert!(build(&valid_pts, &[-1.0, 2.0], 1, 1.0).is_err());
        assert!(build(&valid_pts, &[f32::NAN, 2.0], 1, 1.0).is_err());
        assert!(build(&valid_pts, &[f32::INFINITY, 2.0], 1, 1.0).is_err());
        assert!(build(&valid_pts, &[1e-9, 2.0], 1, 1.0).is_err());

        // Non-finite and huge coordinates / half-widths / steps.
        assert!(build(&[[f32::NAN, 0.0, 0.0], [0.0, 0.0, -1.0]], &valid_hw, 1, 1.0).is_err());
        assert!(
            build(
                &[[f32::INFINITY, 0.0, 0.0], [0.0, 0.0, -1.0]],
                &valid_hw,
                1,
                1.0
            )
            .is_err()
        );
        assert!(build(&[[1e20, 0.0, 0.0], [1e20, 0.0, -10.0]], &valid_hw, 1, 1.0).is_err());
        assert!(build(&valid_pts, &[1e20, 2.0], 1, 1.0).is_err());
        assert!(build(&valid_pts, &valid_hw, 1, 1e20).is_err());

        // Degenerate geometry: duplicate points, vertical segment, hairpin, 3-point loop.
        assert!(build(&[[1.0, 0.0, 1.0], [1.0, 0.0, 1.0]], &valid_hw, 1, 1.0).is_err());
        assert!(build(&[[0.0, 0.0, 0.0], [0.0, 10.0, 0.0]], &valid_hw, 1, 1.0).is_err());
        assert!(
            build(
                &[[0.0, 0.0, 0.0], [0.0, 0.0, -10.0], [0.0, 0.0, 0.0]],
                &[2.0, 2.0, 2.0],
                1,
                1.0,
            )
            .is_err()
        );
        // Vertical V-turn where horizontal tangent cancels to zero.
        assert!(
            build(
                &[[0.0, 0.0, 0.0], [0.0, 8.0, -6.0], [0.0, 16.0, 0.0]],
                &[2.0, 2.0, 2.0],
                1,
                1.0,
            )
            .is_err()
        );

        // Huge sizes and overflows.
        assert!(build(&valid_pts, &valid_hw, usize::MAX, 1.0).is_err());
        assert!(build(&valid_pts, &valid_hw, i32::MAX as usize, 1.0).is_err());
        assert!(build(&valid_pts, &valid_hw, MAX_COLUMNS + 1, 1.0).is_err());

        let many_pts: Vec<[f32; 3]> = (0..1_500).map(|i| [0.0, 0.0, -(i as f32)]).collect();
        let many_hw = vec![1.0_f32; many_pts.len()];
        // 1500 * (2000 + 1) = 3,001,500 > MAX_VERTICES (2,000,000).
        assert!(build(&many_pts, &many_hw, 2_000, 10.0).is_err());
    }

    #[test]
    fn minimal_single_quad_and_sloped_closed_loop() {
        // Minimal 2-point, 1-column ribbon produces 4 vertices and 2 triangles.
        let quad = build(&[[0.0, 0.0, 0.0], [0.0, 0.0, -4.0]], &[2.5, 2.5], 1, 1.0)
            .expect("valid single quad");
        assert_eq!(quad.vertices.len(), 4);
        assert_eq!(quad.tangents.len(), 4);
        assert_eq!(quad.indices, vec![0, 1, 2, 1, 3, 2]);
        assert_all_triangles_cw_from_above(&quad);

        // Undulating sloped closed loop translated away from the origin.
        let segments = 48_usize;
        let radius = 40.0_f32;
        let offset = [250.0_f32, 15.0, -180.0];
        let mut pts = Vec::with_capacity(segments + 1);
        for i in 0..=segments {
            if i == segments {
                pts.push(pts[0]);
            } else {
                let a = TAU * (i as f32) / (segments as f32);
                pts.push([
                    offset[0] + radius * a.cos(),
                    offset[1] + 6.0 * a.sin(),
                    offset[2] + radius * a.sin(),
                ]);
            }
        }
        let hw = vec![5.0_f32; pts.len()];
        let loop_ribbon = build(&pts, &hw, 2, 8.0).expect("valid sloped closed loop");
        let stride = 3;
        for c in 0..stride {
            assert_eq!(
                loop_ribbon.vertices[c],
                loop_ribbon.vertices[segments * stride + c]
            );
            assert_eq!(
                loop_ribbon.normals[c],
                loop_ribbon.normals[segments * stride + c]
            );
            assert_eq!(
                loop_ribbon.tangents[c],
                loop_ribbon.tangents[segments * stride + c]
            );
        }
        assert_all_triangles_cw_from_above(&loop_ribbon);
    }
}
