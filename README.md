# Godot Riverforge

Riverforge is a Godot 4.8 addon for creating rivers, lakes, moats and waterfalls in the 3D editor. You can bend a stream around a hill, narrow it under a bridge and widen it where it enters a lake. When you move the curve, the banks and the opening in the lake follow it.

[Documentation](https://scottdavis.github.io/godot_riverforge/) | [Editor guide](https://scottdavis.github.io/godot_riverforge/editor.html) | [GDScript and shader examples](https://scottdavis.github.io/godot_riverforge/examples.html)

[![River curve and width handles in the Godot editor](docs/media/curve-ui.png)](https://scottdavis.github.io/godot_riverforge/editor.html#curve)

See [Riverforge in Elarath: The Broken World](https://scottdavis.github.io/godot_riverforge/#examples) for examples from [the game](https://elarath.com/).

Riverforge was inspired by [Waterways](https://github.com/Arnklit/Waterways) and its approach to shaping rivers with curves in Godot.

## Getting started

Use Godot 4.8 with Forward+ for the included water and lava materials. Follow the [installation instructions](https://scottdavis.github.io/godot_riverforge/#install) to download the addon for your platform or [build it from source](#build-and-run).

- **Try the demo.** Open the project with the native library installed and press **F5**. Press **B** to see a moat or **W** to see a waterfall. Press **Space** on the river or moat to switch between water and lava. You can also start with lava using `godot -- --lava`.
- **Edit a river.** Open [the practice scene](demo/editor_garden.tscn), select **Meander** and press **F** in the 3D viewport. Drag a white circle to move a bend or a green square to widen the river.
- **Start in your own scene.** Follow [Creating a River](https://scottdavis.github.io/godot_riverforge/editor.html#new-river) to draw your first path. Riverforge creates the water surface. You'll need to shape the ground beneath it yourself.

## Lakes, oceans and underwater shading

- [Draw Water](https://scottdavis.github.io/godot_riverforge/editor.html#lake) traces a freeform lake in the 3D viewport. Open [the example lake](demo/lake.tscn) to edit a live feeder.
- [Terrain3D ocean integration](https://scottdavis.github.io/godot_riverforge/editor.html#ocean) aligns the last section of an open river with the ocean material's `sea_level`. Assign Terrain3D's `M_ocean.tres` to **Ocean Material** and overlap the shore by **Ocean Blend Length**. The bundled shader fades into the ocean. Terrain3D controls the waves. Call `request_rebuild()` after editing sea level in place.
- [Underwater shading](https://scottdavis.github.io/godot_riverforge/editor.html#depth) adds camera tint and depth-based absorption. Enable it on RiverforgeWaves and use `depth_at(world_position)` for submersion queries.

### Try the river mouth

[Watch the river flow into the ocean in 1080p](https://scottdavis.github.io/godot_riverforge/#estuary)

Open [demo/estuary.tscn](demo/estuary.tscn) and press **F6**. **Space** toggles blending, **C** cycles views and **[ / ]** adjust sea level. [Compare the 1080p captures](https://scottdavis.github.io/godot_riverforge/editor.html#ocean).

The demo uses [Terrain3D](https://github.com/TokisanGames/Terrain3D) 1.1.0's example ocean shader and a modified material on a finite grid. [MIT license and credits](demo/terrain3d/LICENSE.txt). No Terrain3D installation is required for this scene.

## Build and run

Install stable Rust and Godot 4.8. From this directory run `cargo build --locked`. Create `addons/riverforge/bin` and copy your platform's library from `target/debug` into it.

| Platform | Library |
| --- | --- |
| Windows x86-64 | `riverforge.dll` |
| Linux x86-64 | `libriverforge.so` |
| macOS Apple silicon | `libriverforge.dylib` |

CI produces separate archives for each platform. The Mac build is unsigned and has no Intel slice. Godot 4.8 is the tested runtime. The Rust bindings use the 4.7 API subset.

Open `project.godot` in the editor and press F5. To use Riverforge elsewhere, copy the whole `addons/riverforge` directory, including the matching native library, into your project before opening it.

[Editor guide with screenshots and a video of the curve controls](https://scottdavis.github.io/godot_riverforge/editor.html)

For an editable example open [the editor garden](demo/editor_garden.tscn). Select **Moat**, choose **NorthFork**, and press **Connect river**. The scene also has a separate waterfall and a meandering river. Frame any selected node with **F** in the 3D viewport.

## Create a river

To create a river at runtime, put this code in the `_ready()` method of a `Node3D`. The first point is at the origin and the second is 12 meters away along the negative Z axis.

```gdscript
var river := preload("res://addons/riverforge/river.gd").new()
var path := Curve3D.new()
path.add_point(Vector3.ZERO)
path.add_point(Vector3(0, 0, -12))
river.curve = path
river.half_widths = PackedFloat32Array([2.0, 3.0])
var surface := ShaderMaterial.new()
surface.shader = preload("res://addons/riverforge/water.gdshader")
river.river_material = surface
add_child(river)
```

Each width is the distance from the centerline to one bank, in local units. This example widens from four to six units. The U coordinate crosses the river and V increases downstream. Use `river_material` for automatic shader parameters. An inherited `material_override` takes priority and bypasses these bindings. For a loop set `path.closed = true` or repeat both the first point and its width at the end. Generated meshes rebuild on mount and are excluded from saved scenes.

Author the curve in code or assign a Curve3D resource in the inspector. With the Riverforge plugin enabled, select the river in 3D. Drag white circles to move points (Shift for height), amber and pink diamonds to shape incoming and outgoing tangents, and green squares to widen both banks. Keep widths smaller than the local bend radius to prevent the banks overlapping. Increase length divisions to capture narrow width changes. Use waterfall mode for vertical drops. Avoid abrupt reversals. Only call the native builder on the main thread.

## Materials and flow maps

The bundled Forward+ shaders live in `addons/riverforge`. Water samples the visible bottom through the screen and depth buffers. Lava writes opaque depth. Both use animated UVs. This is a visual effect without fluid simulation or ray-traced transmission.

Riverforge makes a local copy of the material on each mesh rebuild. Set custom parameters on the template before assignment. After editing a template in place, call `river.request_rebuild()` to refresh the copy. Shared textures stay shared.

To use an existing padded flow atlas, assign `river.flow_map` and set `river.baked_steps` to the step count used at bake time. Zero uses the current mesh's automatic count. Keep the original path orientation and width profile. A changed curve may need a new bake. No atlas is required for the procedural current.

| Shader input | Meaning |
| --- | --- |
| `i_curve_steps` | Number of steps along the ribbon |
| `i_valid_flowmap` | True when a flow texture is assigned |
| `i_flowmap` | Flow direction in red and green, with 0.5 neutral and positive green downstream |
| `i_uv2_sides` | Number of cells per side, rounded up from the square root of the step count |

UV2 tiles fill each column before the next. The shader accounts for a one-cell border on all sides. Seam vertices are duplicated only for mapped ribbons. The tangent follows increasing U and the binormal follows decreasing V, matching Godot PlaneMesh. Existing Waterways scenes still use their original nodes. Scene conversion and map baking are separate work.

## Circular pools, moats and connected flows

Press **B** in the demo to switch between the river and a connected moat. **Space** changes the material in either view. Start directly in the molten example with `godot -- --basin --lava`.

```gdscript
var moat := RiverforgeBasin.new()
moat.inner_radius = 3.5
moat.outer_radius = 7.0
moat.channels = PackedVector3Array([
    Vector3(224, 1.4, -20), # Feeder
    Vector3(54, 1.2, 20),   # Outlet
])
add_child(moat)
```

Set `inner_radius` to zero for a full pond. Each channel specifies heading in degrees from local +X toward +Z, half-width and signed length. Negative lengths flow into the basin and positive lengths flow out. Reverse `circulation` to reverse the current around the island. Assign the entire channels array after editing it in code, or call `rebuild()`.

### Connect in the editor

Enable **Riverforge** under Project Settings > Plugins (enabled in this demo), add a **RiverforgeBasin** and select it in the 3D view.

- **Add inlet** or **Add outlet** starts placement. Click beyond the bank to set the end. Adjust heading, half-width and length in the inspector. **Reverse** swaps the flow direction. Right-click or Escape cancels placement.
- For an existing open RiverforgeRiver, choose the visible river in the dropdown and press **Connect river**. Use the same elevation as the basin. Riverforge trims the near end, takes its width and direction, and joins the sampled path to the rim with shared vertices. The basin material covers the entire surface.
- Connections are live. Editing a curve, changing widths, moving either node or resizing the basin recalculates the mouth and current. The scene stores the path to the original river. While the basin draws the joined surface, the source keeps its editable curve. **Disconnect**, hiding the basin or deleting it restores the original ribbon. Undo and redo work in the editor. An invalid join falls back to a separate ribbon and reconnects automatically when corrected. Unloading the source closes its mouth until the river returns.

Up to 32 connections can share one flat mesh. Mouths must have separate banks. Avoid crossing the channels further downstream. Sloping joins, river-to-river intersections and changing water levels are unsupported.

Water entering a moat splits around the island and flows toward the outlets. Change the width or direction of an inlet and Riverforge recalculates the current. You can also set circulation to keep water moving around the island. The water level stays fixed even if the inlet and outlet widths differ.

The default is water. Assign a ShaderMaterial using `lava.gdshader` to `basin_material` for lava. Custom basin shaders use planar UVs, `UV2` for signed local XZ velocity including speed, and `COLOR.b` for distance from the bank (zero at the edge). The U axis is scaled by 0.5, so halve the X current for UV advection. The bundled shaders select this layout with `i_basin`. Existing ribbon shaders need this adaptation to follow joined currents.

## Waterfalls

Press **W** in the demo, or launch with `godot -- --waterfall`. Select a RiverforgeRiver and open **Waterfall** in the inspector. Click **Pick waterfall on curve**, then click the numbered lip and a lower downstream landing in the 3D view. The selection is one undoable edit. You can also choose the two points from the inspector dropdowns.

```gdscript
# Indexes in code start at zero. The inspector labels points from one.
river.waterfall_start = 1
river.waterfall_end = 2
river.waterfall_enabled = true
river.impact_foam = 0.9
river.impact_mist = 0.65
```

The falling sheet replaces the span between the two points, including any intermediate handles. The rest of the path remains a river. The sheet uses flight time to accelerate the streaks, adds foam at the landing and emits soft billboard mist. Set the mist to zero to remove the emitter. This is local spray, not volumetric fog.

The prototype supports one drop per open river, including a vertical drop. Leave the material empty for the bundled water shader. A custom shader stays assigned. To animate it, read flight time fraction, sheet coverage and impact weight from vertex color RGB, and use the uniforms `i_fall_duration` (seconds) and `i_impact_foam`. Clear any baked flow atlas or material override before enabling a drop. Keep drops on a separate river from flat basin connections. Point selections are indices, so recheck them after inserting or deleting control points.

For a lavafall, assign a ShaderMaterial using `lava.gdshader` to **River Material** and set **Impact Mist** to zero to remove water spray. The crust accelerates down the curve. At the default `flow_speed` of 0.16, it crosses the drop in the calculated flight time. Zero stops the flow. Set `churn_speed` and `heat_pulse_strength` to zero as well for a still surface.

## Wind and buoyancy

Run `godot --script res://demo/buoyancy.gd` to see the [raft and buoy](https://scottdavis.github.io/godot_riverforge/#waves) move against a fixed gauge.

Add a `RiverforgeWaves` child to a water ribbon or basin. Set `wind` to the world XZ wind velocity in metres per second. The included water shader replaces its UV swell with the physics-driven wave when the child is present. Wave crests taper to zero at the banks.

```gdscript
var waves := RiverforgeWaves.new()
waves.wind = Vector2(8, 0)
river.add_child(waves)
# Each physics tick, sample the body position on the surface being drawn.
var hit := waves.sample_surface(global_position)
if not hit.is_empty():
    print(hit.height, hit.normal, hit.velocity)
```

Sample the basin for a joined river. Height is world Y, the normal follows the displaced triangle, and velocity is the vertical wave motion. The query returns an empty dictionary outside the mesh. Apply your own buoyancy and drag forces. Horizontal current, arbitrary vertex shaders and changes to the collision mesh are outside this API.

## Tests

Install the native library and put Godot on your PATH before running these commands.

```sh
cargo test --locked
godot --headless --import
godot --headless --script res://tests/river.gd
```

Use `godot --fixed-fps 60 --resolution 1280x720 --script res://tests/lava_velocity.gd` to measure crust acceleration at three heights on a 20 m lavafall.

With a graphical display and Forward+, run `godot --script res://tests/surfaces.gd` to check shallow-water transmission and lava opacity with MSAA disabled and at 4×.

Released under the [MIT license](LICENSE).
