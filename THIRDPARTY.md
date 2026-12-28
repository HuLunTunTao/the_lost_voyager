# 第三方许可与致谢

感谢以下项目和作者。本页列出项目使用的第三方组件、改编内容与许可。部分早期美术素材的作者和许可尚未确认，详见[素材来源索引](docs/asset_sources.md)。

## Engine, bindings and input

| Component | Credits | License |
| --- | --- | --- |
| [Godot Engine](https://godotengine.org/) | Godot Engine contributors | [MIT and bundled notices](https://godotengine.org/license/) |
| [godot-cpp](https://github.com/godotengine/godot-cpp) | Godot Engine contributors | [MIT at the pinned revision](https://github.com/godotengine/godot-cpp/blob/507ed9d840c01a3c5b2a39af8bb4000bfac30bf5/LICENSE.md) |
| [G.U.I.D.E.](https://github.com/godotneers/G.U.I.D.E) | Jan Thomä | [MIT](addons/guide/LICENSE.md) |

## Planet, star and distortion shaders

The following adaptations use shader code published under [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). The license on each post covers the code only. The README shows captures from this project.

| Local file | Source and credit | Changes |
| --- | --- | --- |
| [planet.gdshader](resource/shader/space/planet.gdshader) | [Animated Pixel Art Planet](https://godotshaders.com/shader/animated-pixel-art-planet/) by HyperlinkYourHeart | Bounded loops and control flow for the Compatibility renderer. |
| [star.gdshader](resource/shader/space/star.gdshader) | [LAVA shader animated](https://godotshaders.com/shader/lava-shader-animated/) by miwls | Pixelated stellar surface, convection and corona. |
| [electric_area.gdshader](resource/shader/fx/electric_area.gdshader) | [Water reflection and distortion simulation shader](https://godotshaders.com/shader/2dwater-reflection-and-distortion-simulation-shader/) by ohmygodUnderATK | Screen distortion for electric fields. The local header credits xcv145336. |

## 舰船美术

- 巡洋舰船体和引擎动画 `resource/sprite/ship/klaed/battlecruiser_{base,engine}.png` 来自 Foozle 的 [Void - Fleet Pack 1 - Kla'ed](https://foozlecc.itch.io/void-fleet-pack-1)，采用 [CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/)。此项仅涵盖已确认的两张贴图。
- 旧版备用图集 `resource/sprite/plane/Spaceship_Asset.png` 来自 Guardian 的 [Black/Yellow Spaceship Asset](https://guardian5.itch.io/spaceship-asset)。作者允许在商业游戏中使用和修改，禁止将图集作为素材转售或分发。公开源码包应排除此文件，除非另获授权。仓库文件与[作者发布的预览图](https://img.itch.zone/aW1hZ2UvMTQ5ODU2LzY4NjUxOS5wbmc=/original/KPnBgg.png) 的 SHA-256 一致（`7c00abebb20d98a96ae82448f4c44587dd279ae5803f6c276e74a0ab9706b696`）。

## 生成素材与原创录音

- 项目作者确认启动插画 `resource/ui/hangar_sunset.png`、空间站和炮塔均使用 ChatGPT ImageGen 生成。参见 [OpenAI 使用条款](https://openai.com/policies/terms-of-use/)和[素材索引](docs/asset_sources.md#启动插画)。
- 站内角色图集 `resource/sprite/rpg/station_girl_sheet.png` 由项目作者使用 [KsanaDock](https://www.ksanadock.ai/zh) 创作。其[隐私政策](https://www.ksanadock.ai/zh/privacy)未说明生成素材的商用与源文件再分发权限，需另行核实。
- 旧版喷气与停机音效 `resource/sound/jet.ogg` 和 `resource/sound/shut_down.mp3` 由项目作者本人录制创作。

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
See the [MIT notice](scene/vfx/laser_beam/GDQUEST_LICENSE.txt).

## Fusion Pixel Font

The UI, HUD and Chinese lettering in the [README banner](docs/images/voyager/title.svg) use `resource/font/fusion-pixel-12px-monospaced-zh_hans.ttf`
from [TakWolf/fusion-pixel-font](https://github.com/TakWolf/fusion-pixel-font)
release 2026.11.10 (12px monospaced, Simplified Chinese).

The font is licensed under the SIL Open Font License 1.1.
See the [font license](resource/font/fusion-pixel-OFL.txt).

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

## MIT license for the two MIT portal shaders

- Swirling Portal (2D, procedural, open / close) — pixeldreamerstudio (2026)
- 2D Swirling Vortex Portal — Stinkysunstep (2025)

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
