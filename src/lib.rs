use godot::classes::{
    ArrayMesh,
    mesh::{ArrayType, PrimitiveType},
};
use godot::prelude::*;

mod ribbon;

struct Riverforge;

#[gdextension]
unsafe impl ExtensionLibrary for Riverforge {}

#[derive(GodotClass)]
#[class(init, base=RefCounted)]
struct RiverforgeBuilder;

#[godot_api]
impl RiverforgeBuilder {
    #[func]
    fn build_mesh(
        &self,
        points: PackedVector3Array,
        half_widths: PackedFloat32Array,
        columns: i32,
        steps: f32,
    ) -> Option<Gd<ArrayMesh>> {
        // Reject oversized or mismatched arrays before copying from Godot.
        if points.len() > ribbon::MAX_ROWS || points.len() != half_widths.len() {
            return None;
        }
        let points: Vec<_> = points.as_slice().iter().map(|v| [v.x, v.y, v.z]).collect();
        let data = ribbon::build(
            &points,
            half_widths.as_slice(),
            columns.try_into().ok()?,
            steps,
        )
        .inspect_err(|err| godot_warn!("Riverforge: {err}"))
        .ok()?;
        let vectors = |v: Vec<[f32; 3]>| -> PackedVector3Array {
            v.into_iter()
                .map(|[x, y, z]| Vector3::new(x, y, z))
                .collect()
        };
        let uv: PackedVector2Array = data
            .uvs
            .into_iter()
            .map(|[x, y]| Vector2::new(x, y))
            .collect();
        let mut arrays = VarArray::new();
        arrays.resize(ArrayType::MAX.ord() as usize, &Variant::nil());
        arrays.set(
            ArrayType::VERTEX.ord() as usize,
            &vectors(data.vertices).to_variant(),
        );
        arrays.set(
            ArrayType::NORMAL.ord() as usize,
            &vectors(data.normals).to_variant(),
        );
        arrays.set(ArrayType::TEX_UV.ord() as usize, &uv.to_variant());
        arrays.set(
            ArrayType::INDEX.ord() as usize,
            &PackedInt32Array::from(data.indices.as_slice()).to_variant(),
        );
        let mut mesh = ArrayMesh::new_gd();
        mesh.add_surface_from_arrays(PrimitiveType::TRIANGLES, &arrays);
        (mesh.get_surface_count() == 1).then_some(mesh)
    }
}
