# Copyright and licensing · 版权与许可

[English](README.md) · [简体中文](README.zh-CN.md) · [GNU AGPL v3](LICENSE)

## Builder MCP for macOS

- **Original work / 原作** — [Builder MCP · 方块工坊](https://github.com/IAFEnvoy/BuilderMCP), © IAFEnvoy and contributors.
- **Upstream version / 上游版本** — [v0.3.2](https://github.com/IAFEnvoy/BuilderMCP/releases/tag/v0.3.2), commit [95ad56d](https://github.com/IAFEnvoy/BuilderMCP/commit/95ad56db2bda3c12ca8fcae98785b0b79e3a52dc).
- **Modified version / 修改版** — [Builder MCP for macOS](https://github.com/Eldershi/builder-mcp-macos), © 2026 Eldershi and contributors, for their respective modifications.
- **Modification date / 修改日期** — 2026-12-26.

This is an independently maintained adaptation. The upstream project provides the editor core, structure handling, local MCP service and application icons. This edition adds a SwiftUI and AppKit workspace, a SceneKit canvas, built-in Metal lighting and local shader pack import, free camera controls, resource pack indexing and support for Sponge schematics. Original authors retain their rights in their work. Please direct reports about this edition to its own repository.

本项目为独立维护的修改版。编辑器核心、结构文件处理、本机 MCP 服务及应用图标源自上游。此版本增加了 SwiftUI 与 AppKit 工作区、SceneKit 画布、内置 Metal 光影预览与本机光影包导入、自由视角、资源包索引及 Sponge 蓝图支持。原作者保留其作品的权利。本版本的问题请反馈至本仓库。

The covered program is distributed under the **GNU Affero General Public License, version 3**. You may copy, modify and redistribute it under the terms of the [full license](LICENSE). It comes without warranty, including any implied warranty of merchantability or fitness for a particular purpose, to the extent permitted by law. [Source code and build scripts](https://github.com/Eldershi/builder-mcp-macos) are available to users of this edition, including those interacting through MCP. When providing a modified version over a network, see section 13 of the license.

本程序按 **GNU Affero 通用公共许可证第 3 版**发布。你可以依照[许可全文](LICENSE)复制、修改和再分发。在法律允许的范围内，程序不提供任何担保，包括适销性和特定用途适用性的默示担保。所有用户均可访问本版本的[源代码和构建脚本](https://github.com/Eldershi/builder-mcp-macos)，包括通过 MCP 使用本程序的用户。通过网络提供修改版时，请参见许可证第 13 条。

## Third-party materials · 第三方内容

[Connected texture layout](src/connected-textures.js) adapts code from Create's [AllCTTypes](https://github.com/Creators-of-Create/Create/blob/mc1.21.1-6.0.10/src/main/java/com/simibubi/create/foundation/block/connected/AllCTTypes.java). The [Create code license](https://github.com/Creators-of-Create/Create/blob/mc1.21.1-6.0.10/LICENSE.md) is reproduced below. Create artwork is licensed separately and is excluded.

[连接纹理布局](src/connected-textures.js)改编自 Create 的 AllCTTypes，适用下方 MIT 许可。Create 的美术资源另有授权，本仓库未收录。

The [Metal tools](tools/metal) operate on files supplied locally. [BSL Shaders](https://capttatsu.com/bslshaders/) by Capt Tatsu, MakeUp – Ultra Fast by Javier Garduño and other supported packs remain the property of their respective authors. The repository excludes pack archives, converted shader programs, extracted textures and private presets. Each pack's terms apply to its use, modification and redistribution. Dependencies listed in the npm and Cargo lockfiles retain their respective licenses.

[Metal 工具](tools/metal)读取用户自行提供的本地文件。Capt Tatsu 的 BSL Shaders、Javier Garduño 的 MakeUp – Ultra Fast 及其他支持的光影包归各自作者所有。仓库不含光影包、转换后的着色器、提取的贴图或私人预设。使用、修改和再分发时请遵循各光影包的许可。npm 和 Cargo 锁文件列出的依赖保留各自的许可。

Minecraft is a trademark of Microsoft. This is an unofficial project, independent of Mojang, Microsoft and Apple. All trademarks belong to their respective owners.

Minecraft 是微软的商标。本项目由社区独立维护，与 Mojang、微软及苹果无隶属关系。所有商标归各自权利人所有。

## Create · MIT License

```text
Copyright (c) The Create Team / The Creators of Create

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
```
