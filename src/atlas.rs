//! Pure-Rust tiled UV2 flow-atlas ribbon mesh generator.
//!
//! Produces the same river geometry, normals, tangents, primary UVs, and
//! triangle winding as [`crate::ribbon::build`], while packing each
//! longitudinal step `s in 0..steps` into its own tile of a square `side × side`
//! UV2 atlas (`side = ceil(sqrt(steps))`, `cell = (s / side, s % side)`). Seam
//! rows are duplicated wherever consecutive steps wrap to a new atlas column so
//! no triangle ever bridges disconnected tiles.

use crate::ribbon::{
    MAX_COLUMNS, MAX_COORD, MAX_ROWS, Ribbon, check_output_caps, clean_zero, compute_frames,
    push_quad_row_indices, push_row_vertices,
};

/// Returns `ceil(sqrt(steps))` using exact integer arithmetic for `steps >= 1`.
#[inline]
pub(crate) fn grid_side(steps: usize) -> usize {
    debug_assert!(steps >= 1);
    let root = steps.isqrt();
    if root * root == steps { root } else { root + 1 }
}

/// Returns the `(x, y)` atlas tile coordinates `(floor(step / side), step % side)`.
#[inline]
pub(crate) fn tile_cell(step: usize, side: usize) -> (usize, usize) {
    (step / side, step % side)
}

/// Validates that `steps` is an exact finite positive integer within supported
/// bounds and returns it as `usize`.
fn parse_flow_steps(steps: f32) -> Result<usize, &'static str> {
    if !steps.is_finite() || steps < 1.0 {
        return Err("steps must be a finite positive integer");
    }
    if steps.fract() != 0.0 {
        return Err("steps must be an integer");
    }
    if steps > MAX_COORD || steps > MAX_ROWS as f32 {
        return Err("steps exceeds maximum supported magnitude");
    }
    let steps_usize = steps as usize;
    if steps_usize == 0 || steps_usize as f32 != steps {
        return Err("steps must be an exact positive integer");
    }
    Ok(steps_usize)
}

/// Builds a flow-atlas ribbon mesh along a sampled 3D centerline.
///
/// - `points` / `half_widths` / `columns`: identical validation and geometry to
///   [`crate::ribbon::build`].
/// - `steps`: finite positive integer value specifying the count of
///   longitudinal atlas tiles; must evenly divide the number of row intervals
///   (`points.len() - 1`).
///
/// Primary `uvs` preserve the arc-length contract (`u` across `[0, 1]`, `v`
/// along `[0, steps]`). Secondary `uv2s` map step `s` into atlas cell
/// `(floor(s / side), s % side)` where `side = ceil(sqrt(steps))`, with
/// `UV2 = (cell + (across, local_row / intervals_per_step)) / side`.
pub fn build_flow(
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
    if rows > MAX_ROWS {
        return Err("point count exceeds maximum supported size");
    }
    if columns > MAX_COLUMNS {
        return Err("columns exceeds maximum supported size");
    }

    let steps = parse_flow_steps(steps)?;
    let quad_rows = rows - 1;
    if quad_rows % steps != 0 {
        return Err("steps must evenly divide row intervals");
    }

    let intervals_per_step = quad_rows / steps;
    let side = grid_side(steps);

    // Consecutive steps within the same atlas column share an identical UV2 seam
    // row (`(cell_y + 1) / side == ((cell_y + 1) + 0) / side`). Wrapping from
    // `cell_y = side - 1` to `(cell_x + 1, 0)` jumps in UV2 and requires one
    // duplicated seam row.
    let seam_duplicates = (steps - 1) / side;
    let emitted_rows = rows
        .checked_add(seam_duplicates)
        .ok_or("flow mesh dimensions overflow row count")?;

    let (verts_per_row, vertex_count, index_count) =
        check_output_caps(emitted_rows, quad_rows, columns)?;
    let frames = compute_frames(points, half_widths)?;

    let mut vertices = Vec::with_capacity(vertex_count);
    let mut normals = Vec::with_capacity(vertex_count);
    let mut tangents = Vec::with_capacity(vertex_count);
    let mut uvs = Vec::with_capacity(vertex_count);
    let mut uv2s = Vec::with_capacity(vertex_count);
    let mut indices = Vec::with_capacity(index_count);

    let steps_f32 = steps as f32;
    let side_f64 = side as f64;
    let cols_f64 = columns as f64;
    let intervals_f64 = intervals_per_step as f64;

    let mut emitted_row_count: usize = 0;

    let mut emit_row =
        |centerline_row: usize, cell_x: usize, cell_y: usize, local_row: usize| -> usize {
            push_row_vertices(
                points,
                half_widths,
                &frames,
                centerline_row,
                columns,
                steps_f32,
                &mut vertices,
                &mut normals,
                &mut tangents,
                &mut uvs,
            );

            let local_v = if local_row == 0 {
                0.0_f64
            } else if local_row == intervals_per_step {
                1.0_f64
            } else {
                local_row as f64 / intervals_f64
            };
            let uv2_y = if cell_y + 1 == side && local_row == intervals_per_step {
                1.0_f32
            } else {
                clean_zero(((cell_y as f64 + local_v) / side_f64) as f32)
            };

            for c in 0..=columns {
                let across = if c == 0 {
                    0.0_f64
                } else if c == columns {
                    1.0_f64
                } else {
                    c as f64 / cols_f64
                };
                let uv2_x = if cell_x + 1 == side && c == columns {
                    1.0_f32
                } else {
                    clean_zero(((cell_x as f64 + across) / side_f64) as f32)
                };
                uv2s.push([uv2_x, uv2_y]);
            }

            let row_index = emitted_row_count;
            emitted_row_count += 1;
            row_index
        };

    let mut prev_emitted: usize = 0;
    for s in 0..steps {
        let (cell_x, cell_y) = tile_cell(s, side);
        let base_row = s * intervals_per_step;

        // Emit the starting row for step 0 and whenever a new atlas column
        // begins (`cell_y == 0`), duplicating the seam row so no triangle
        // bridges across disconnected atlas columns.
        if cell_y == 0 {
            prev_emitted = emit_row(base_row, cell_x, cell_y, 0);
        }

        for local_r in 1..=intervals_per_step {
            let curr_emitted = emit_row(base_row + local_r, cell_x, cell_y, local_r);
            push_quad_row_indices(
                &mut indices,
                prev_emitted,
                curr_emitted,
                columns,
                verts_per_row,
            );
            prev_emitted = curr_emitted;
        }
    }

    debug_assert_eq!(emitted_row_count, emitted_rows);
    debug_assert_eq!(vertices.len(), vertex_count);
    debug_assert_eq!(uv2s.len(), vertex_count);
    debug_assert_eq!(indices.len(), index_count);

    Ok(Ribbon {
        vertices,
        normals,
        tangents,
        uvs,
        uv2s: Some(uv2s),
        indices,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ribbon::{
        self, MAX_VERTICES,
        tests::{assert_all_triangles_cw_from_above, len3, sub3},
    };
    use std::f32::consts::TAU;

    fn assert_no_triangles_bridge_tiles(ribbon: &Ribbon, steps: usize) {
        let uv2s = ribbon.uv2s.as_ref().expect("flow mesh must include uv2s");
        let side = grid_side(steps);
        let side_f = side as f32;
        let eps = 1.0e-5_f32;

        for (tri_idx, tri) in ribbon.indices.chunks_exact(3).enumerate() {
            let i0 = tri[0] as usize;
            let i1 = tri[1] as usize;
            let i2 = tri[2] as usize;
            let t0 = uv2s[i0];
            let t1 = uv2s[i1];
            let t2 = uv2s[i2];

            // Compute the centroid in atlas cell coordinates to identify the
            // triangle's owning tile, then verify every vertex lies inside that
            // exact tile's closed UV2 box.
            let cx = ((t0[0] + t1[0] + t2[0]) / 3.0) * side_f;
            let cy = ((t0[1] + t1[1] + t2[1]) / 3.0) * side_f;
            let cell_x = cx.floor() as usize;
            let cell_y = cy.floor() as usize;
            let step = cell_x * side + cell_y;
            assert!(
                step < steps,
                "triangle {tri_idx} centroid fell outside active tiles: cell=({cell_x},{cell_y}), steps={steps}"
            );

            let min_u = cell_x as f32 / side_f - eps;
            let max_u = (cell_x + 1) as f32 / side_f + eps;
            let min_v = cell_y as f32 / side_f - eps;
            let max_v = (cell_y + 1) as f32 / side_f + eps;

            for &(u, v) in &[(t0[0], t0[1]), (t1[0], t1[1]), (t2[0], t2[1])] {
                assert!(
                    u >= min_u && u <= max_u && v >= min_v && v <= max_v,
                    "triangle {tri_idx} bridges tiles: uv2=({u},{v}) outside tile ({cell_x},{cell_y}) [{min_u}..{max_u}] x [{min_v}..{max_v}]"
                );
            }
        }
    }

    fn assert_same_triangle_geometry_as_plain_ribbon(
        points: &[[f32; 3]],
        half_widths: &[f32],
        columns: usize,
        steps: usize,
        flow: &Ribbon,
    ) {
        let plain =
            ribbon::build(points, half_widths, columns, steps as f32).expect("plain ribbon");
        assert_eq!(flow.indices.len(), plain.indices.len());

        for (tri_slot, (&fi, &pi)) in flow.indices.iter().zip(plain.indices.iter()).enumerate() {
            let fi = fi as usize;
            let pi = pi as usize;
            assert_eq!(
                flow.vertices[fi], plain.vertices[pi],
                "vertex mismatch at index slot {tri_slot}"
            );
            assert_eq!(
                flow.normals[fi], plain.normals[pi],
                "normal mismatch at index slot {tri_slot}"
            );
            assert_eq!(
                flow.tangents[fi], plain.tangents[pi],
                "tangent mismatch at index slot {tri_slot}"
            );
            assert_eq!(
                flow.uvs[fi], plain.uvs[pi],
                "primary UV mismatch at index slot {tri_slot}"
            );
        }
    }

    #[test]
    fn grid_side_and_cell_mapping_exact() {
        let cases = [
            (1, 1),
            (2, 2),
            (3, 2),
            (4, 2),
            (5, 3),
            (6, 3),
            (9, 3),
            (10, 4),
            (16, 4),
            (17, 5),
            (25, 5),
            (26, 6),
            (1_000_000, 1_000),
            (1_000_001, 1_001),
        ];
        for (steps, expected_side) in cases {
            let side = grid_side(steps);
            assert_eq!(side, expected_side, "grid_side({steps})");
            assert!(side * side >= steps);
            assert!((side - 1) * (side - 1) < steps);
        }

        // Verify column-major cell order: x = floor(s / side), y = s % side.
        assert_eq!(tile_cell(0, 2), (0, 0));
        assert_eq!(tile_cell(1, 2), (0, 1));
        assert_eq!(tile_cell(2, 2), (1, 0));
        assert_eq!(tile_cell(3, 2), (1, 1));
        assert_eq!(tile_cell(0, 3), (0, 0));
        assert_eq!(tile_cell(2, 3), (0, 2));
        assert_eq!(tile_cell(3, 3), (1, 0));
        assert_eq!(tile_cell(4, 3), (1, 1));
    }

    #[test]
    fn single_step_and_non_uniform_rows_preserve_primary_uv_and_row_based_uv2() {
        // Non-uniform spacing: 2m then 8m -> arc-length v at row 1 is 0.2,
        // while row-based UV2.y at row 1 is 0.5.
        let points = [[0.0, 0.0, 0.0], [0.0, 0.0, -2.0], [0.0, 0.0, -10.0]];
        let half_widths = [2.0, 3.0, 4.0];
        let columns = 2;

        let flow = build_flow(&points, &half_widths, columns, 1.0).expect("valid 1-step flow mesh");
        assert_eq!(flow.vertices.len(), points.len() * (columns + 1));
        assert_all_triangles_cw_from_above(&flow);
        assert_no_triangles_bridge_tiles(&flow, 1);
        assert_same_triangle_geometry_as_plain_ribbon(&points, &half_widths, columns, 1, &flow);

        let uv2s = flow.uv2s.as_ref().expect("uv2s present");
        let stride = columns + 1;
        // Row 1 primary UV.y follows arc length (0.2), while UV2.y follows local row fraction (0.5).
        for c in 0..=columns {
            let idx = stride + c;
            let expected_u = c as f32 / columns as f32;
            assert!((flow.uvs[idx][0] - expected_u).abs() < 1e-6);
            assert!((flow.uvs[idx][1] - 0.2).abs() < 1e-5);
            assert!((uv2s[idx][0] - expected_u).abs() < 1e-6);
            assert!((uv2s[idx][1] - 0.5).abs() < 1e-6);
        }
    }

    #[test]
    fn multi_step_atlas_tiling_seam_duplication_and_geometry_equivalence() {
        for &(steps, intervals_per_step, columns) in &[
            (2, 3, 2),
            (3, 2, 3),
            (4, 1, 2),
            (4, 3, 4),
            (5, 2, 2),
            (7, 2, 3),
            (9, 2, 2),
            (10, 1, 3),
        ] {
            let quad_rows = steps * intervals_per_step;
            let rows = quad_rows + 1;
            let points: Vec<[f32; 3]> = (0..rows)
                .map(|r| [0.5 * (r as f32).sin(), 0.25 * r as f32, -(r as f32) * 3.0])
                .collect();
            let half_widths: Vec<f32> = (0..rows).map(|r| 2.0 + 0.1 * (r % 5) as f32).collect();

            let flow =
                build_flow(&points, &half_widths, columns, steps as f32).expect("valid flow mesh");
            let side = grid_side(steps);
            let expected_seam_dups = (steps - 1) / side;
            let expected_rows = rows + expected_seam_dups;
            let stride = columns + 1;

            assert_eq!(flow.vertices.len(), expected_rows * stride);
            assert_eq!(flow.normals.len(), expected_rows * stride);
            assert_eq!(flow.tangents.len(), expected_rows * stride);
            assert_eq!(flow.uvs.len(), expected_rows * stride);
            assert_eq!(flow.uv2s.as_ref().unwrap().len(), expected_rows * stride);
            assert_eq!(flow.indices.len(), quad_rows * columns * 6);

            assert_all_triangles_cw_from_above(&flow);
            assert_no_triangles_bridge_tiles(&flow, steps);
            assert_same_triangle_geometry_as_plain_ribbon(
                &points,
                &half_widths,
                columns,
                steps,
                &flow,
            );

            // Verify exact UV2 formula on every emitted row and verify seam
            // duplicates share geometry/normals/tangents/primary UVs while
            // jumping cleanly to the next atlas column.
            let uv2s = flow.uv2s.as_ref().unwrap();
            let mut emitted_row = 0_usize;
            for s in 0..steps {
                let (cell_x, cell_y) = tile_cell(s, side);
                if cell_y == 0 {
                    if s > 0 {
                        // Previous emitted row ended column `cell_x - 1` at y = 1.0;
                        // this row begins column `cell_x` at y = 0.0 with identical
                        // 3D position, normal, tangent, and primary UV.
                        let prev_base = (emitted_row - 1) * stride;
                        let curr_base = emitted_row * stride;
                        for c in 0..=columns {
                            assert_eq!(flow.vertices[prev_base + c], flow.vertices[curr_base + c]);
                            assert_eq!(flow.normals[prev_base + c], flow.normals[curr_base + c]);
                            assert_eq!(flow.tangents[prev_base + c], flow.tangents[curr_base + c]);
                            assert_eq!(flow.uvs[prev_base + c], flow.uvs[curr_base + c]);
                            assert!((uv2s[prev_base + c][1] - 1.0).abs() < 1e-6);
                            assert_eq!(uv2s[curr_base + c][1], 0.0);
                        }
                    }
                    for c in 0..=columns {
                        let expected_u2 = (cell_x as f32 + c as f32 / columns as f32) / side as f32;
                        let expected_v2 = cell_y as f32 / side as f32;
                        let actual = uv2s[emitted_row * stride + c];
                        assert!((actual[0] - expected_u2).abs() < 1e-6);
                        assert!((actual[1] - expected_v2).abs() < 1e-6);
                    }
                    emitted_row += 1;
                }

                for local_r in 1..=intervals_per_step {
                    let frac = local_r as f32 / intervals_per_step as f32;
                    for c in 0..=columns {
                        let expected_u2 = (cell_x as f32 + c as f32 / columns as f32) / side as f32;
                        let expected_v2 = (cell_y as f32 + frac) / side as f32;
                        let actual = uv2s[emitted_row * stride + c];
                        assert!((actual[0] - expected_u2).abs() < 1e-6);
                        assert!((actual[1] - expected_v2).abs() < 1e-6);
                    }
                    emitted_row += 1;
                }
            }
            assert_eq!(emitted_row, expected_rows);
        }
    }

    #[test]
    fn closed_loop_flow_mesh_preserves_smooth_seam_and_distinct_uv2_endpoints() {
        let radius = 60.0_f32;
        let half_width = 12.0_f32;
        let steps = 8_usize;
        let intervals_per_step = 4_usize;
        let segments = steps * intervals_per_step;
        let columns = 4_usize;

        let mut points = Vec::with_capacity(segments + 1);
        for i in 0..=segments {
            if i == segments {
                points.push(points[0]);
            } else {
                let angle = TAU * (i as f32) / (segments as f32);
                points.push([
                    radius * angle.cos(),
                    3.0 * (2.0 * angle).sin(),
                    radius * angle.sin(),
                ]);
            }
        }
        let half_widths = vec![half_width; points.len()];

        let flow =
            build_flow(&points, &half_widths, columns, steps as f32).expect("valid closed flow");
        assert_all_triangles_cw_from_above(&flow);
        assert_no_triangles_bridge_tiles(&flow, steps);
        assert_same_triangle_geometry_as_plain_ribbon(&points, &half_widths, columns, steps, &flow);

        let side = grid_side(steps); // 3
        let stride = columns + 1;
        let last_row_offset = flow.vertices.len() - stride;
        let uv2s = flow.uv2s.as_ref().unwrap();
        let (last_cx, last_cy) = tile_cell(steps - 1, side); // (2, 1)

        for c in 0..=columns {
            assert!(len3(sub3(flow.vertices[c], flow.vertices[last_row_offset + c])) < 1e-5);
            assert_eq!(flow.normals[c], flow.normals[last_row_offset + c]);
            assert_eq!(flow.tangents[c], flow.tangents[last_row_offset + c]);
            assert_eq!(flow.uvs[c][1], 0.0);
            assert_eq!(flow.uvs[last_row_offset + c][1], steps as f32);

            let across = c as f32 / columns as f32;
            assert!((uv2s[c][0] - across / side as f32).abs() < 1e-6);
            assert_eq!(uv2s[c][1], 0.0);
            assert!(
                (uv2s[last_row_offset + c][0] - (last_cx as f32 + across) / side as f32).abs()
                    < 1e-6
            );
            assert!(
                (uv2s[last_row_offset + c][1] - (last_cy as f32 + 1.0) / side as f32).abs() < 1e-6
            );
        }
    }

    #[test]
    fn rejects_invalid_steps_divisibility_degenerate_and_output_caps() {
        let pts_6: Vec<[f32; 3]> = (0..6).map(|i| [0.0, 0.0, -(i as f32) * 2.0]).collect();
        let hw_6 = vec![2.0_f32; 6];

        // Basic invalid inputs.
        assert!(build_flow(&[], &[], 1, 1.0).is_err());
        assert!(build_flow(&[[0.0, 0.0, 0.0]], &[1.0], 1, 1.0).is_err());
        assert!(build_flow(&pts_6, &[2.0; 5], 1, 1.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 0, 1.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 0.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, -1.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 0.5).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 1.5).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, f32::NAN).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, f32::INFINITY).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, f32::NEG_INFINITY).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 1.0e20).is_err());

        // `pts_6` has 5 row intervals: only 1 and 5 divide 5.
        assert!(build_flow(&pts_6, &hw_6, 1, 2.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 3.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 4.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 6.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, (MAX_ROWS + 1) as f32).is_err());
        assert!(build_flow(&pts_6, &hw_6, 1, 1.0).is_ok());
        assert!(build_flow(&pts_6, &hw_6, 1, 5.0).is_ok());

        // Column cap / overflow.
        assert!(build_flow(&pts_6, &hw_6, MAX_COLUMNS + 1, 1.0).is_err());
        assert!(build_flow(&pts_6, &hw_6, usize::MAX, 1.0).is_err());

        // Degenerate centerline rejected identically to `ribbon::build`.
        assert!(build_flow(&[[0.0, 0.0, 0.0], [0.0, 10.0, 0.0]], &[2.0, 2.0], 1, 1.0).is_err());
        assert!(
            build_flow(
                &[[0.0, 0.0, 0.0], [0.0, 0.0, -2.0]],
                &[f32::NAN, 2.0],
                1,
                1.0
            )
            .is_err()
        );

        // Output vertex cap must account for duplicated seam rows:
        // 499 rows (498 intervals = 6 * 83) * 4001 verts/row = 1,996,499 <= MAX_VERTICES (2,000,000),
        // but with steps = 6 (side = 3, 1 seam duplicate), emitted rows = 500 ->
        // 500 * 4001 = 2,000,500 > MAX_VERTICES, so `build_flow` must reject it.
        let rows = 499_usize;
        let columns = 4_000_usize;
        assert!(rows * (columns + 1) <= MAX_VERTICES);
        assert!((rows + 1) * (columns + 1) > MAX_VERTICES);
        let cap_pts: Vec<[f32; 3]> = (0..rows).map(|i| [0.0, 0.0, -(i as f32)]).collect();
        let cap_hw = vec![1.0_f32; rows];
        assert!(build_flow(&cap_pts, &cap_hw, columns, 6.0).is_err());
        // With steps = 2 (side = 2, 0 seam duplicates), output stays within MAX_VERTICES.
        assert!(build_flow(&cap_pts, &cap_hw, columns, 2.0).is_ok());
    }
}
