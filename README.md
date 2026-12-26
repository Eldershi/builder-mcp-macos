**English** · [简体中文](README.zh-CN.md)

# Builder MCP for macOS

[**Download Builder MCP v0.3.4 for Mac (.dmg)**](https://github.com/Eldershi/builder-mcp-macos/releases/download/v0.3.4/Builder-MCP-0.3.4-universal.dmg) · [Release notes](https://github.com/Eldershi/builder-mcp-macos/releases/tag/v0.3.4) · [SHA-256](https://github.com/Eldershi/builder-mcp-macos/releases/download/v0.3.4/SHA256SUMS.txt)

**macOS 14 or later · Apple Silicon and Intel · Simplified Chinese interface**

Open the DMG, drag **Builder MCP** to **Applications**, then eject the disk image. Quit any other copy of Builder MCP before opening the installed app.

This build uses an ad hoc signature and has no Apple notarization. macOS may block the first launch. Check the [Apple guidance on opening downloaded apps](https://support.apple.com/en-us/102445) if you see a warning.

**[Metal lighting preview](#metal-lighting-preview) is built into the DMG.** Click the sun in the toolbar to try it. Choose **导入光影包** in the **光影** panel to import a local ZIP.

Build Minecraft structures on a Mac, inspect them from inside and out, and let an MCP client edit the same scene. A command that places a wall appears on the canvas immediately. Press **⌘Z** to undo it.

This is an independent macOS adaptation of [IAFEnvoy’s Builder MCP v0.3.2](https://github.com/IAFEnvoy/BuilderMCP/releases/tag/v0.3.2). The workspace uses SwiftUI and AppKit, with SceneKit for standard editing and Metal for live lighting on the same canvas. The editor retains the upstream Rust/Tauri service and JavaScript scene logic. The current macOS interface is in Simplified Chinese.

[Build](#build-on-macos) · [First structure](#edit-a-structure) · [MCP setup](#connect-an-mcp-client) · [Copyright](NOTICE.md)

## Build on macOS

Install **Node.js 24** with npm, **Rust stable** with Cargo, and **Xcode** with the macOS 26 SDK or newer. The deployment target is macOS 14. Liquid Glass controls appear on macOS 26 and later.

```sh
git clone https://github.com/Eldershi/builder-mcp-macos.git
cd builder-mcp-macos
npm ci
npm test
npm run tauri build -- --bundles app -- --locked
```

Open `src-tauri/target/release/bundle/macos/Builder MCP.app`. For development, run `npm run tauri dev`. The app shares its bundle identifier and default MCP port with upstream Builder MCP. Quit other copies before opening it.

## Edit a structure

1. Press **⇧⌘P** to open **资源包** (Resource Packs). Import a Minecraft client JAR you own for vanilla block models. Add mod JARs, resource pack ZIPs or unpacked folders for extra blocks. Higher entries take priority.
2. Open a structure with **⌘O**, or select a block and place it on the work plane. Use **/** to search. Favorites are shared across projects. The **+** in the hotbar saves working materials per document.
3. Use the inspector to choose a background, a repeating floor pattern, time and weather. The floor and sky are preview layers and stay out of your exported structure.
4. Press **⇧⌘E** to export a copy. Choose the target Java version for Java formats, or select transparent PNG for an image.

| Structure format | Support |
| --- | --- |
| Java structures / Create `.nbt` | Read and write |
| Litematica `.litematic` | Read and write. Imported regions merge into one scene. |
| WorldEdit / Sponge `.schem` | Read v2 and v3, write v3 |
| Bedrock `.mcstructure` | Read and write |

Keep original files when working with complex modded structures. The editor supports selected block entity fields, including banners, jigsaws and chest loot tables. Other machine data, entities and biomes may be lost when saving.

### Camera and tools

| Action | Control |
| --- | --- |
| Orbit / pan | Drag / Shift-drag |
| Zoom at pointer / frame the build | Scroll or pinch / F |
| Enter free view | Tab with the canvas focused, or **视角 → 自由视角** |
| Look / move / rise / descend | Mouse / WASD / Space / Shift |
| Resume editing at the current view | Esc or Tab |
| Select / box select / fill | V / B / G |
| Place / replace / erase / pick | P / R / E / I |
| Select hotbar material | 1–9 |

Free view pauses editing and lets the camera pass through walls. Exit to work on the interior without losing the selection.

## Connect an MCP client

Open **MCP 设置** with **⇧⌘M**. Check the displayed address and access level. The default endpoint is `http://127.0.0.1:38741/mcp` and the initial permission is read/write. Choose read-only for inspection or disable access when unused. Resource pack imports require a separate opt-in each session.

For example, register the default address in Codex while Builder MCP is open.

```sh
codex mcp add buildermcp --url http://127.0.0.1:38741/mcp
```

For a first check, ask the client to inspect the active build without changing it.

> Call `get_scene`, then `capture_screenshot`. Describe the entrance and suggest two materials from `search_palette` that match the roof.

See [tool definitions](src/mcp-tools.json) for arguments. Block coordinates are `[x, y, z]`, with +X east, +Y up and +Z south.

## Metal lighting preview

1. Click the sun in the toolbar or enable **画布光影** in the **光影** panel. **Builder Metal** is the default on a fresh install. It uses the current structure, camera and work plane without a shader pack or a running game.
2. Choose **导入光影包** next to the lighting menu and select a local ZIP up to 24 MiB. The preview starts immediately. The app saves the name and numeric settings locally. Reimporting the same name updates that entry. The minus button removes the entry and keeps the original file.
3. Adjust brightness or exposure and saturation in the panel. The button between **增强** (Enhance) and **重置** (Reset) opens levels, color, warmth and bloom controls. Set time, weather, sky and floor in **检查器**.
4. For BSL you can also select an extracted folder or a matching `.zip.txt` preset beside the ZIP. Toggle **沿用实例预设** to compare the preset with the pack defaults. Choose **基础光照** for SceneKit lighting or turn the preview off to resume standard editing.

The editor's Metal shaders use supported parameters such as time-of-day colors, sun angle and tone curves. Coverage varies by pack. The app does not execute GLSL from ZIPs or reproduce the full Iris rendering pipeline. The result can differ from the game.

| Import support | Packs |
| --- | --- |
| Import and Metal rendering checked with local ZIPs | BSL, Complementary Reimagined, Complementary Unbound, Photon, Bliss, MakeUp Ultra Fast, Sildur’s Enhanced Default |
| Parser checks with synthetic parameters only | Solas, Rethinking Voxels, Mellow, Super Duper Vanilla |

Versions and forks can change their settings layout. An unsupported import preserves the current selection. The DMG excludes third-party packs, presets and game assets.

### Development and verification

Run `npm run test:metal` on a Metal-capable Mac to check built-in lighting, synthetic pack import and reset. Add `-- /path/to/pack.zip` to check a local ZIP.

For a separate developer build that translates selected BSL terrain, shadow and post-processing passes, install Python 3, Clang, glslang and SPIRV-Cross and supply your own permitted copy of [BSL Shaders](https://capttatsu.com/bslshaders/) 10.1.8. Normal previews require none of these tools.

```sh
python3 tools/metal/build.py /path/to/BSL_v10.1.8.zip
npm run build:mac-metal
```

The [conversion tools](tools/metal) generate files in `tools/metal/generated/` locally. Check the pack terms before sharing a custom build.

## Copyright and license

Original Builder MCP © IAFEnvoy and contributors. macOS modifications © 2026 Eldershi and contributors, modified 2026-12-26. Distributed under the [GNU Affero General Public License v3](LICENSE), without warranty. See the [bilingual notices](NOTICE.md) for upstream attribution, changes, source access and the Create MIT license.

This community project is independent of Mojang, Microsoft and Apple.
