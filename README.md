# Godot Riverforge

A Rust GDExtension for turning Godot 4.8 curves into variable-width river and lava meshes. Attach a material to the mesh to control its appearance. The demo uses an animated current to show how the UVs follow a bend.

## Build and run

Install stable Rust and Godot 4.8. From this directory run `cargo build --locked`. Create `addons/riverforge/bin` and copy your platform's library from `target/debug` into it.

| Platform | Library |
| --- | --- |
| Windows x86-64 | `riverforge.dll` |
| Linux x86-64 | `libriverforge.so` |
| macOS Apple silicon | `libriverforge.dylib` |

CI produces separate archives for each platform. The Mac build is unsigned and has no Intel slice. Godot 4.8 is the tested runtime. The Rust bindings use the 4.7 API subset.

Open `project.godot` in the editor and press F5. To use Riverforge elsewhere, copy the whole `addons/riverforge` directory, including the matching native library, into your project before opening it.

## Create a river

```gdscript
var river := preload("res://addons/riverforge/river.gd").new()
var path := Curve3D.new()
path.add_point(Vector3.ZERO)
path.add_point(Vector3(0, 0, -12))
river.curve = path
river.half_widths = PackedFloat32Array([2.0, 3.0])
add_child(river)
```

Each width is the distance from the centerline to one bank, in local units. This example widens from four to six units. The U coordinate crosses the river and V increases downstream. Use `material_override` to supply a shader. For a loop set `path.closed = true` or repeat both the first point and its width at the end. Generated meshes rebuild on mount and are excluded from saved scenes.

Author the curve in code or assign a Curve3D resource in the inspector. The node has no Path3D editing gizmo. Keep widths smaller than the local bend radius to prevent the banks overlapping. Increase length divisions to capture narrow width changes. Vertical drops and abrupt reversals are unsupported. Only call the native builder on the main thread.

The first milestone covers mesh generation and initialization during scene loading. Existing Waterways scenes still use Waterways. Automatic migration, flow simulation and ray-traced transmission are outside this build.

## Tests

With the native library installed and Godot on PATH, run:

```sh
cargo test --locked
godot --headless --import
godot --headless --script res://tests/river.gd
```

Released under the [MIT license](LICENSE).
