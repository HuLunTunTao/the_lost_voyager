# Third-party

## Startup illustration

`resource/ui/hangar_sunset.png` was converted from a user-supplied JPEG identified by filename as Google Gemini output. Model, version and license were not recorded. See [asset sources](docs/asset_sources.md#启动插画).

## GDQuest Harvester laser VFX

The laser script and scene are adapted from
[gdquest-demos/godot-2d-space-game](https://github.com/gdquest-demos/godot-2d-space-game)
(Harvester).

Copied into `scene/vfx/laser_beam/`:

| This repo | Upstream |
| --- | --- |
| `scene/vfx/laser_beam/laser_beam.gd` | `project/vfx/laser_beam/laser_beam.gd` (MIT) |
| `scene/vfx/laser_beam/laser_beam.tscn` | `project/vfx/laser_beam/laser_beam.tscn` (MIT) |
| `scene/vfx/laser_beam/GDQUEST_LICENSE.txt` | `LICENSE` |

The particle texture `ion_spark.svg` was drawn independently using a radial gradient for this project. No Harvester artwork is included.

Damage-over-time numbers come from `project/ships/guns/laser_gun/laser_gun.tscn`
(`damage_per_second = 300`). The rest of Harvester is not included.

Copyright (c) 2020-present GDQuest.
See `scene/vfx/laser_beam/GDQUEST_LICENSE.txt`.

## Fusion Pixel Font

UI and HUD text uses `resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf`
from [TakWolf/fusion-pixel-font](https://github.com/TakWolf/fusion-pixel-font)
release 2026.11.10 (12px monospaced, Simplified Chinese).

The font is licensed under the SIL Open Font License 1.1.
See `resource/font/fusion-pixel-OFL.txt`.

## Gate portal shaders

Four portal shaders under `resource/shader/fx/gate/` are adapted from
godotshaders.com for the jump gate energy surface (the Portals shader was
evaluated and removed). Their shader bodies are kept as published; adaptations
add attribution headers, a shared `open_amount` uniform (and `activity` where
the original had none) for open/close and boost, set the previously unset
`rim_color_source` in the swirl material, and append project-written
pixel-stylization helpers (`pixel_grid`, `color_levels`, `pixel_snap()`,
`quantize_color()`).

| This repo | Upstream | Author | License |
| --- | --- | --- | --- |
| `gate_portal_swirling.gdshader` | [Swirling Portal (2D, procedural, open / close)](https://godotshaders.com/shader/swirling-portal-2d-procedural-open-close/) | pixeldreamerstudio | MIT |
| `gate_portal_swirl.gdshader` | [swirl portal](https://godotshaders.com/shader/swirl-portal/) | quangtran | CC0 1.0 |
| `gate_portal_texture_vortex.gdshader` | [2D Swirling Vortex Portal](https://godotshaders.com/shader/2d-swirling-vortex-portal/) | Stinkysunstep | MIT |
| `gate_portal_wormhole.gdshader` | [Wormhole / Blackhole](https://godotshaders.com/shader/wormhole-blackhole/) | hoxsec | CC0 1.0 |

The seamless textures `resource/sprite/jump_gate/portal_noise.png` and
`portal_cloud.png` are generated in-house by `tools/generate_portal_noise.py`.
No upstream images, videos or demo assets are included.

## 2d Nebula Shader

The cloud shading in `resource/shader/space/space_background.gdshader` is
adapted from [2d Nebula Shader](https://godotshaders.com/shader/2d-nebula-shader/)
by flytrap (2022), published under [CC0 1.0 Universal](https://creativecommons.org/publicdomain/zero/1.0/).
The adaptation uses Godot's FastNoiseLite for cached fBm, camera parallax
and map-specific colors. It retains this project's star renderer.
No upstream images, videos or demo assets are included.
