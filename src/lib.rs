use godot::classes::{
    ArrayMesh,
    mesh::{ArrayType, PrimitiveType},
};
use godot::prelude::*;

mod atlas;
mod basin;
mod ribbon;

struct Riverforge;

#[gdextension]
unsafe impl ExtensionLibrary for Riverforge {}

#[derive(GodotClass)]
#[class(tool, init, base=RefCounted)]
struct RiverforgeBuilder;

fn ribbon_to_array_mesh(data: ribbon::Ribbon) -> Option<Gd<ArrayMesh>> {
    let vectors = |v: Vec<[f32; 3]>| -> PackedVector3Array {
        v.into_iter()
            .map(|[x, y, z]| Vector3::new(x, y, z))
            .collect()
    };
    let uvs = |v: Vec<[f32; 2]>| -> PackedVector2Array {
        v.into_iter().map(|[x, y]| Vector2::new(x, y)).collect()
    };
    let tangents = PackedFloat32Array::from(data.tangents.as_flattened());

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
    arrays.set(ArrayType::TANGENT.ord() as usize, &tangents.to_variant());
    arrays.set(
        ArrayType::TEX_UV.ord() as usize,
        &uvs(data.uvs).to_variant(),
    );
    if let Some(uv2s) = data.uv2s {
        arrays.set(ArrayType::TEX_UV2.ord() as usize, &uvs(uv2s).to_variant());
    }
    arrays.set(
        ArrayType::INDEX.ord() as usize,
        &PackedInt32Array::from(data.indices.as_slice()).to_variant(),
    );
    let mut mesh = ArrayMesh::new_gd();
    mesh.add_surface_from_arrays(PrimitiveType::TRIANGLES, &arrays);
    (mesh.get_surface_count() == 1).then_some(mesh)
}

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
        // Reject oversized, negative, or mismatched inputs before copying from Godot.
        if points.len() > ribbon::MAX_ROWS || points.len() != half_widths.len() {
            return None;
        }
        let columns: usize = columns.try_into().ok()?;
        let points: Vec<_> = points.as_slice().iter().map(|v| [v.x, v.y, v.z]).collect();
        let data = ribbon::build(&points, half_widths.as_slice(), columns, steps)
            .inspect_err(|err| godot_warn!("Riverforge: {err}"))
            .ok()?;
        ribbon_to_array_mesh(data)
    }

    #[func]
    fn build_flow_mesh(
        &self,
        points: PackedVector3Array,
        half_widths: PackedFloat32Array,
        columns: i32,
        steps: f32,
    ) -> Option<Gd<ArrayMesh>> {
        // Reject oversized, negative, or mismatched inputs before copying from Godot.
        if points.len() > ribbon::MAX_ROWS || points.len() != half_widths.len() {
            return None;
        }
        let columns: usize = columns.try_into().ok()?;
        let points: Vec<_> = points.as_slice().iter().map(|v| [v.x, v.y, v.z]).collect();
        let data = atlas::build_flow(&points, half_widths.as_slice(), columns, steps)
            .inspect_err(|err| godot_warn!("Riverforge: {err}"))
            .ok()?;
        ribbon_to_array_mesh(data)
    }
}
