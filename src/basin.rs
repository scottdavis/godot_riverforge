//! An annulus or disk with radial, constant-width channels. The channel's
//! first row reuses the outer ring indices, including across angle zero.
use godot::classes::{
    ArrayMesh,
    mesh::{ArrayType, PrimitiveType},
};
use godot::prelude::*;
use std::f64::consts::TAU;

const BANDS: usize = 12;
const ACROSS: usize = 12;

#[derive(Default)]
struct Surface {
    xz: Vec<[f32; 2]>,
    // x/z velocity and normalized distance from a bank
    field: Vec<[f32; 3]>,
    indices: Vec<i32>,
}

impl Surface {
    fn add(&mut self, p: [f64; 2], v: [f64; 2], bank: f64) -> i32 {
        let id = self.xz.len() as i32;
        self.xz.push(p.map(|x| x as f32));
        let drag = (bank * 4.).clamp(0., 1.);
        self.field
            .push([(v[0] * drag) as f32, (v[1] * drag) as f32, bank as f32]);
        id
    }

    fn quad(&mut self, a: i32, b: i32, c: i32, d: i32) {
        self.indices.extend_from_slice(&[a, b, c, b, d, c]);
    }
}

// Potential flow in a disk or annulus. Expand the mouths' signed radial
// velocity in Fourier modes. The reflected term makes the island impermeable.
// The mean term distributes any unmatched volume over the surface area.
struct Current {
    mean: f64,
    modes: Vec<[f64; 2]>,
}

impl Current {
    fn new(mouths: &[(f64, f64)], ports: &[[f64; 3]]) -> Self {
        let mut modes = vec![[0., 0.]; if mouths.is_empty() { 0 } else { 32 }];
        let mut mean = 0.;
        for (&(angle, spread), port) in mouths.iter().zip(ports) {
            let sign = port[2].signum();
            mean += 2. * sign * spread / TAU;
            for (i, pair) in modes.iter_mut().enumerate() {
                let n = (i + 1) as f64;
                let amplitude = 4. * sign * (n * spread).sin() / (TAU * n) * (1. - n / 33.);
                let (s, c) = (angle * n).sin_cos();
                pair[0] += amplitude * c;
                pair[1] += amplitude * s;
            }
        }
        Self { mean, modes }
    }

    // Both radii are fractions of the outer radius.
    fn velocity(&self, x: f64, z: f64, r: f64, hole: f64, spin: f64) -> [f64; 2] {
        let mut radial = if r > 0. {
            self.mean * (r * r - hole * hole) / (r * (1. - hole * hole))
        } else {
            0.
        };
        let mut tangent = spin;
        let (mut c, mut s) = (x, z);
        let mut power = 1.;
        let ratio = if r > 0. { (hole / r).powi(2) } else { 0. };
        let mut reflected = ratio;
        let mut inner = hole * hole;
        for &[a, b] in &self.modes {
            let factor = power / (1. - inner);
            radial += factor * (1. - reflected) * (a * c + b * s);
            tangent += factor * (1. + reflected) * (b * c - a * s);
            (c, s) = (c * x - s * z, c * z + s * x);
            power *= r;
            reflected *= ratio;
            inner *= hole * hole;
        }
        // Suppress spectral ringing on the solid outer bank. Mouth vertices
        // are constrained to the channel velocity by the caller.
        if r >= 1. {
            radial = 0.;
        }
        let divisor = (radial.hypot(tangent) / 2.).max(1.);
        [
            (x * radial - z * tangent) / divisor,
            (z * radial + x * tangent) / divisor,
        ]
    }
}

fn generate(
    inner: f64,
    outer: f64,
    segments: usize,
    ports: &[[f64; 3]],
    circulation: f64,
    profiles: &[Vec<[f64; 3]>],
) -> Result<Surface, &'static str> {
    if (inner != 0. && !(0.05..=100_000.0).contains(&inner))
        || profiles.len() > ports.len()
        || !(inner + 0.05..=100_000.0).contains(&outer)
        || !(16..=2048).contains(&segments)
        || ports.len() > 32
        || !(-1.0..=1.0).contains(&circulation)
    {
        return Err("Check basin radii, resolution and circulation");
    }
    let mut mouths = Vec::new();
    let mut angles = Vec::new();
    for &[degrees, width, length] in ports {
        if !degrees.is_finite()
            || !(0.05..=outer * 0.8).contains(&width)
            || !(0.05..=100_000.0).contains(&length.abs())
        {
            return Err("A channel needs a finite heading, positive half-width and signed length");
        }
        let angle = degrees.rem_euclid(360.0).to_radians();
        let spread = (width / outer).asin();
        for &(other, arc) in &mouths {
            if angle_distance(angle, other) <= spread + arc + 1e-5 {
                return Err("Channel mouths must have separate banks");
            }
        }
        mouths.push((angle, spread));
        for j in 0..=ACROSS {
            let offset = width * (2.0 * j as f64 / ACROSS as f64 - 1.0);
            angles.push((
                (angle + (offset / outer).asin()).rem_euclid(TAU),
                Some((mouths.len() - 1, j)),
            ));
        }
    }
    for i in 0..segments {
        let angle = i as f64 * TAU / segments as f64;
        if mouths
            .iter()
            .all(|&(a, w)| angle_distance(angle, a) > w + 0.25 * TAU / segments as f64)
        {
            angles.push((angle, None));
        }
    }
    angles.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut mesh = Surface::default();
    let mut starts = vec![[0i32; ACROSS + 1]; ports.len()];
    let current = Current::new(&mouths, ports);
    let disk = inner == 0.0;
    if disk {
        mesh.add([0., 0.], current.velocity(1., 0., 0., 0., 0.), 1.);
    }
    let mut spokes = Vec::new();
    for (angle, port) in angles {
        let (z, x) = angle.sin_cos();
        let mut spoke = [0; BANDS + 1];
        for (j, id) in spoke.iter_mut().enumerate().skip(usize::from(disk)) {
            let t = j as f64 / BANDS as f64;
            let radius = inner + (outer - inner) * t;
            let speed = circulation * if disk { t } else { 1.0 };
            let mut v = current.velocity(
                x,
                z,
                if j == BANDS { 1. } else { radius / outer },
                inner / outer,
                speed,
            );
            let mut bank = if disk {
                (2.0 * (1.0 - t)).min(1.)
            } else {
                2.0 * t.min(1. - t)
            };
            if let Some((k, col)) = port {
                let across = 1.0 - (2. * col as f64 / ACROSS as f64 - 1.).abs();
                let blend = (2. * t - 1.).max(0.);
                let (s, c) = mouths[k].0.sin_cos();
                let sign = ports[k][2].signum();
                v = [
                    v[0] * (1. - blend) + sign * c * blend,
                    v[1] * (1. - blend) + sign * s * blend,
                ];
                bank += blend * across;
            }
            *id = mesh.add([x * radius, z * radius], v, bank);
        }
        if let Some((k, col)) = port {
            starts[k][col] = spoke[BANDS];
        }
        spokes.push(spoke);
    }
    for i in 0..spokes.len() {
        let a = spokes[i];
        let b = spokes[(i + 1) % spokes.len()];
        if disk {
            mesh.indices.extend_from_slice(&[0, a[1], b[1]]);
        }
        for j in usize::from(disk)..BANDS {
            mesh.quad(a[j], a[j + 1], b[j], b[j + 1]);
        }
    }
    for (k, &[_, width, length]) in ports.iter().enumerate() {
        let (s, c) = mouths[k].0.sin_cos();
        let mut prev = starts[k];
        // Imported river profiles follow the simple ports, in basin space.
        if k >= ports.len() - profiles.len() {
            let path = &profiles[k - (ports.len() - profiles.len())];
            if path.is_empty()
                || path.len() > 4096
                || mesh.xz.len() + path.len() * (ACROSS + 1) > 262144
            {
                return Err("Invalid connected river size");
            }
            let mut last = [c * outer, s * outer, width];
            for (i, &[x, z, w]) in path.iter().enumerate() {
                let end = path.get(i + 1).unwrap_or(&path[i]);
                let dx = end[0] - last[0];
                let dz = end[1] - last[1];
                let len = dx.hypot(dz);
                if !len.is_finite() || len < 1e-5 || !(0.01..=100000.).contains(&w) {
                    return Err("Invalid river row");
                }
                let (u, v) = (dx / len, dz / len);
                let mut next = [0; ACROSS + 1];
                for (j, id) in next.iter_mut().enumerate() {
                    let side = 2. * j as f64 / ACROSS as f64 - 1.;
                    let pos = [x - v * w * side, z + u * w * side];
                    if pos[0].hypot(pos[1]) <= outer {
                        return Err("River crosses back into basin");
                    }
                    *id = mesh.add(
                        pos,
                        [u * length.signum(), v * length.signum()],
                        1. - side.abs(),
                    );
                }
                for j in 0..ACROSS {
                    mesh.quad(prev[j], next[j], prev[j + 1], next[j + 1]);
                }
                prev = next;
                last = [x, z, w];
            }
            continue;
        }
        let rows = (length.abs() / width * 2.).ceil().clamp(1., 256.) as usize;
        for i in 1..=rows {
            let mut next = [0; ACROSS + 1];
            for (j, id) in next.iter_mut().enumerate() {
                let side = 2. * j as f64 / ACROSS as f64 - 1.;
                let lateral = width * side;
                let along = outer + length.abs() * i as f64 / rows as f64;
                *id = mesh.add(
                    [c * along - s * lateral, s * along + c * lateral],
                    [c * length.signum(), s * length.signum()],
                    1. - side.abs(),
                );
            }
            for j in 0..ACROSS {
                mesh.quad(prev[j], next[j], prev[j + 1], next[j + 1]);
            }
            prev = next;
        }
    }
    for tri in mesh.indices.chunks_exact(3) {
        let [a, b, c] = [tri[0], tri[1], tri[2]].map(|i| mesh.xz[i as usize]);
        let area = (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
        if !area.is_finite() || area <= 0. {
            return Err("Connection folds over. Move the river end outward or widen the bend.");
        }
    }
    Ok(mesh)
}

fn angle_distance(a: f64, b: f64) -> f64 {
    let d = (a - b).abs();
    d.min(TAU - d)
}

#[derive(GodotClass)]
#[class(tool, init, base=RefCounted)]
struct RiverforgeBasinBuilder;

#[godot_api]
impl RiverforgeBasinBuilder {
    #[func]
    fn build_basin(
        &self,
        inner: f64,
        outer: f64,
        segments: i32,
        channels: PackedVector3Array,
        circulation: f64,
        scale: f32,
        paths: Array<PackedVector3Array>,
    ) -> Option<Gd<ArrayMesh>> {
        if channels.len() > 32 || !(0.01..=10000.).contains(&scale) {
            return None;
        }
        let ports: Vec<_> = channels
            .as_slice()
            .iter()
            .map(|p| [p.x as f64, p.y as f64, p.z as f64])
            .collect();
        if paths.len() > ports.len() {
            return None;
        }
        let mut profiles = Vec::new();
        for path in paths.iter_shared() {
            if path.len() > 4096 {
                return None;
            }
            profiles.push(
                path.as_slice()
                    .iter()
                    .map(|p| [p.x as f64, p.y as f64, p.z as f64])
                    .collect(),
            );
        }
        let data = generate(
            inner,
            outer,
            segments.try_into().ok()?,
            &ports,
            circulation,
            &profiles,
        )
        .inspect_err(|e| godot_warn!("Riverforge: {e}"))
        .ok()?;
        let vertices: PackedVector3Array = data
            .xz
            .iter()
            .map(|&[x, z]| Vector3::new(x, 0., z))
            .collect();
        let uv: PackedVector2Array = data
            .xz
            .iter()
            .map(|&[x, z]| Vector2::new(x * 0.5, z) / scale)
            .collect();
        let velocities: PackedVector2Array = data
            .field
            .iter()
            .map(|&[x, z, _]| Vector2::new(x, z))
            .collect();
        let colors: PackedColorArray = data
            .field
            .iter()
            .map(|&[x, z, b]| Color::from_rgb(x * 0.5 + 0.5, z * 0.5 + 0.5, b))
            .collect();
        let normals: PackedVector3Array =
            std::iter::repeat_n(Vector3::UP, vertices.len()).collect();
        let tangents: PackedFloat32Array =
            std::iter::repeat_n([1.0f32, 0., 0., 1.], vertices.len())
                .flatten()
                .collect();
        let mut arrays = VarArray::new();
        arrays.resize(ArrayType::MAX.ord() as usize, &Variant::nil());
        for (kind, values) in [
            (ArrayType::VERTEX, vertices.to_variant()),
            (ArrayType::NORMAL, normals.to_variant()),
            (ArrayType::TANGENT, tangents.to_variant()),
            (ArrayType::TEX_UV, uv.to_variant()),
            (ArrayType::TEX_UV2, velocities.to_variant()),
            (ArrayType::COLOR, colors.to_variant()),
            (
                ArrayType::INDEX,
                PackedInt32Array::from(data.indices.as_slice()).to_variant(),
            ),
        ] {
            arrays.set(kind.ord() as usize, &values);
        }
        let mut mesh = ArrayMesh::new_gd();
        mesh.add_surface_from_arrays(PrimitiveType::TRIANGLES, &arrays);
        (mesh.get_surface_count() == 1).then_some(mesh)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn joined_mouth_crosses_zero_and_has_no_open_edges() {
        for inner in [0., 5.] {
            let mesh =
                generate(inner, 10., 128, &[[0., 2., -8.], [90., 1., 6.]], 0.7, &[]).unwrap();
            let mut edges = std::collections::HashMap::new();
            for tri in mesh.indices.chunks_exact(3) {
                let [a, b, c] = [tri[0], tri[1], tri[2]].map(|i| mesh.xz[i as usize]);
                assert!((b[0] - a[0]) * (c[1] - a[1]) > (b[1] - a[1]) * (c[0] - a[0]));
                for j in 0..3 {
                    let (u, v) = (tri[j], tri[(j + 1) % 3]);
                    *edges.entry((u.min(v), u.max(v))).or_insert(0) += 1;
                }
            }
            let mut shared = 0;
            for ((u, v), count) in edges {
                assert!(count <= 2);
                if [u, v].iter().all(|&id| {
                    let [x, z] = mesh.xz[id as usize];
                    (x.hypot(z) - 10.).abs() < 0.001 && x > 9.7 && z.abs() <= 2.001
                }) {
                    assert_eq!(count, 2);
                    shared += 1;
                }
            }
            assert_eq!(shared, ACROSS);
        }
    }
    #[test]
    fn inlet_splits_around_an_island_and_reverses() {
        let mouths = [(0., 0.2), (TAU / 2., 0.2)];
        for sign in [-1., 1.] {
            let flow = Current::new(&mouths, &[[0., 2., sign], [180., 2., -sign]]);
            for z in [-1., 1.] {
                let v = flow.velocity(0., z, 0.75, 0.5, 0.);
                assert!(v[0] * sign > 0.2 && v[1].abs() < 1e-6);
            }
            assert_eq!(flow.velocity(1., 0., 0.5, 0.5, 0.)[0], 0.);
            assert!(flow.velocity(1., 0., 0., 0., 0.)[0] * sign > 0.1);
        }
    }

    #[test]
    fn rejects_overlapping_mouths_and_bad_dimensions() {
        assert!(generate(4., 10., 64, &[[358., 2., 5.], [2., 1., -7.]], 1., &[]).is_err());
        assert!(generate(10., 10., 64, &[], 1., &[]).is_err());
        assert!(generate(0., 10., 64, &[[30., 1., 0.]], 1., &[]).is_err());
    }
}
