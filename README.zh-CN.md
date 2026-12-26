[English](README.md) · **简体中文**

# 方块工坊 · Builder MCP for macOS

[**下载 Builder MCP v0.3.4 安装包（DMG）**](https://github.com/Eldershi/builder-mcp-macos/releases/download/v0.3.4/Builder-MCP-0.3.4-universal.dmg) · [发布说明](https://github.com/Eldershi/builder-mcp-macos/releases/tag/v0.3.4) · [SHA-256 校验值](https://github.com/Eldershi/builder-mcp-macos/releases/download/v0.3.4/SHA256SUMS.txt)

**macOS 14 及以上 · Apple Silicon 和 Intel 通用 · 简体中文界面**

打开 DMG，把 **Builder MCP** 拖到 **Applications（应用程序）**，然后推出磁盘映像。打开安装好的应用前，请先退出其他 Builder MCP 副本。

此版本采用临时签名，未经过 Apple 公证。首次启动时 macOS 可能阻止打开，遇到提示请参阅 [Apple 关于安全打开应用的说明](https://support.apple.com/zh-cn/102445)。

**安装包已内置 [Metal 光影预览](#metal-光影预览)。** 点顶栏的太阳按钮即可预览。在右侧「光影」里点「导入光影包」，可使用自己的 ZIP。

在 Mac 上搭建 Minecraft 建筑，走进内部查看细节，也可以让 MCP 客户端直接编辑同一个场景。比如让它沿着地基砌一面墙，画布会立即显示结果，按 **⌘Z** 就能撤销。

本项目是 [IAFEnvoy 的 Builder MCP v0.3.2](https://github.com/IAFEnvoy/BuilderMCP/releases/tag/v0.3.2) 的独立 macOS 改编版。工作区使用 SwiftUI 和 AppKit，普通编辑画布使用 SceneKit，开启光影后由 Metal 在同一画布上实时绘制。编辑器保留了上游的 Rust/Tauri 服务与 JavaScript 场景逻辑。当前 macOS 界面为简体中文。

[构建应用](#在-mac-上构建) · [开始搭建](#编辑建筑) · [连接客户端](#连接-mcp-客户端) · [版权声明](NOTICE.md)

## 在 Mac 上构建

准备好 **Node.js 24** 和 npm、**Rust 稳定版** 和 Cargo，以及带有 macOS 26 或更新版本 SDK 的 **Xcode**。项目的最低部署目标为 macOS 14，macOS 26 及以上版本会启用液态玻璃控件。

```sh
git clone https://github.com/Eldershi/builder-mcp-macos.git
cd builder-mcp-macos
npm ci
npm test
npm run tauri build -- --bundles app -- --locked
```

构建完成后打开 `src-tauri/target/release/bundle/macos/Builder MCP.app`。开发时运行 `npm run tauri dev`。本版与原版使用相同的应用标识和默认 MCP 端口，启动前请先退出其他副本。

## 编辑建筑

1. 按 **⇧⌘P** 打开「资源包」。导入你拥有的 Minecraft 客户端 JAR，加载原版方块模型。还可添加模组 JAR、资源包 ZIP 或解包目录。列表中越靠上的资源优先级越高。
2. 按 **⌘O** 打开已有建筑，或者从方块库选择材料，直接在工作平面上放置。按 **/** 搜索方块。收藏在各项目间共享，底部物品栏的 **＋** 用于添加当前文档的常用材料。
3. 在检查器里设置背景、重复铺设的地板、时间和天气。地板与天空只参与画布预览，不会写入导出的建筑。
4. 按 **⇧⌘E** 导出副本。导出 Java 版结构时可指定目标版本。需要展示图时可选透明 PNG。

| 结构格式 | 支持范围 |
| --- | --- |
| Java 版结构 / 机械动力蓝图 `.nbt` | 读取和写入 |
| Litematica 投影 `.litematic` | 读取和写入。多个区域导入后会合并到同一场景。 |
| WorldEdit / Sponge 蓝图 `.schem` | 读取 v2 和 v3，写入 v3 |
| 基岩版结构 `.mcstructure` | 读取和写入 |

处理复杂模组建筑时请保留原件。编辑器可以保存旗帜、拼图方块、箱子战利品表等部分方块实体字段，其他机器数据、实体及生物群系可能在重新保存时丢失。

### 视角与工具

| 操作 | 按键或手势 |
| --- | --- |
| 旋转 / 平移 | 拖动 / 按住 Shift 拖动 |
| 围绕指针缩放 / 聚焦建筑 | 滚轮或双指捏合 / F |
| 进入自由视角 | 画布获得焦点时按 Tab，或选「视角 → 自由视角」 |
| 转头 / 移动 / 上升 / 下降 | 移动鼠标 / WASD / 空格 / Shift |
| 在当前视角继续编辑 | Esc 或 Tab |
| 选择 / 框选 / 批量放置 | V / B / G |
| 放置 / 替换 / 擦除 / 吸取 | P / R / E / I |
| 切换物品栏材料 | 1–9 |

自由视角会暂停方块编辑，镜头可以穿过墙体。进入建筑内部后，退出自由视角即可接着编辑，原选区会保留。

## 连接 MCP 客户端

按 **⇧⌘M** 打开「MCP 设置」，核对服务地址及访问权限。默认地址为 `http://127.0.0.1:38741/mcp`，初始权限为「读取和编辑建筑」。只想检查场景时可选「读取建筑」，不用时可关闭访问。允许客户端导入资源包需要每次单独勾选。

以 Codex 为例，保持 Builder MCP 打开，在终端运行以下命令注册默认地址。

```sh
codex mcp add buildermcp --url http://127.0.0.1:38741/mcp
```

首次连接时，可以先让客户端检查场景，确认它看到的建筑和你一致。

> 请先调用 `get_scene` 和 `capture_screenshot`，描述入口的位置，再用 `search_palette` 找两种适合屋顶的材料。先不要修改建筑。

各工具的参数见[工具定义](src/mcp-tools.json)。方块坐标使用 `[x, y, z]`，+X 朝东，+Y 朝上，+Z 朝南。

## Metal 光影预览

1. 点顶栏的太阳按钮，或在右侧「光影」中勾选「画布光影」。首次使用默认选择 **Builder Metal**。预览直接使用当前建筑、相机和工作平面，无需安装光影包或启动游戏。
2. 点光影列表旁的「导入光影包」按钮，选择本机的 ZIP（最大 24 MiB）。导入成功后立即预览。应用在本机保存名称和数值参数，同名文件重新导入时会更新该条目。点减号可从列表移除，原文件会保留。
3. 可直接调整亮度或曝光和饱和度。点「增强」与「重置」之间的按钮，在独立窗口调整色阶、颜色、冷暖和泛光。在「检查器」里设置时间、天气、天空和地板。
4. BSL 还支持解压目录和与 ZIP 放在一起的同名 `.zip.txt` 预设。切换「沿用实例预设」可比较原始和自定义参数。选择「基础光照」可切回 SceneKit，关闭画布光影则回到普通编辑。

预览使用编辑器自己的 Metal 着色器，从兼容的光影包读取分时光色、日照角度、色调等参数。各包支持的参数不同。应用不会执行 ZIP 里的 GLSL，也不会模拟完整的 Iris 渲染流程，游戏内画面可能有差异。

| 导入支持 | 光影包 |
| --- | --- |
| 已用本地 ZIP 验证导入与 Metal 绘制 | BSL、Complementary Reimagined、Complementary Unbound、Photon、Bliss、MakeUp Ultra Fast、Sildur’s Enhanced Default |
| 仅用模拟参数验证解析 | Solas、Rethinking Voxels、Mellow、Super Duper Vanilla |

不同版本和分支可能使用不同的配置布局。遇到不支持的文件时，应用会保留当前选择。安装包不附带第三方光影、预设或游戏素材。

### 开发与验证

在支持 Metal 的 Mac 上，运行 `npm run test:metal` 可验证内置光影、模拟包导入和重置。追加 `-- /path/to/pack.zip` 可测试本地 ZIP。

若要研究 BSL 地形、阴影和后处理程序的单独转换，可用 Python 3、Clang、glslang、SPIRV-Cross 和自行取得的 [BSL Shaders](https://capttatsu.com/bslshaders/) 10.1.8 构建本地版本。普通预览无需这些工具。

```sh
python3 tools/metal/build.py /path/to/BSL_v10.1.8.zip
npm run build:mac-metal
```

[转换工具](tools/metal)在本机的 `tools/metal/generated/` 生成文件。分享自定义构建前请核对相关光影包的授权条款。

## 版权与许可

Builder MCP 原作 © IAFEnvoy 及贡献者。macOS 修改部分 © 2026 Eldershi 及贡献者，修改日期为 2026-12-26。本项目按 [GNU Affero 通用公共许可证第 3 版](LICENSE) 发布，不提供担保。原作归属、修改范围、源码获取方式和 Create 的 MIT 许可见[中英双语版权声明](NOTICE.md)。

本项目由社区独立维护，与 Mojang、微软及苹果无隶属关系。
