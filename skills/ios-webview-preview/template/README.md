# WebViewPreview

iOS WebView 容器，由 `ios-webview-preview` skill 生成。用来在 iOS 模拟器里预览 H5 / localhost 页面。

## 前置依赖

- macOS
- Xcode（建议 16+，与本模板的 iOS 15 部署目标匹配）
- 命令行工具：`xcode-select --install`
- [xcodegen](https://github.com/yonaskolb/XcodeGen)：`brew install xcodegen`
- iOS 模拟器（首次启动 Xcode 时按提示安装）

## 跑起来

```bash
xcodegen generate
open WebViewPreview.xcodeproj
# Xcode 里选个模拟器，⌘R
```

或命令行：

```bash
xcodebuild -project WebViewPreview.xcodeproj -scheme WebViewPreview \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' build
```

## 修改预览 URL

`WebViewPreview/App/Config.swift` 里的 `AppConfig.targetURL` 是默认值。skill 在调用时会自动替换这个值。运行后也可以**长按导航栏标题**直接弹出输入框改 URL。

## 用户脚本（油猴风格）

右上角齿轮 → 进脚本管理。支持的玩法：

- **新增**：右上 `+`，自动填入油猴风格模板（`// ==UserScript==` 头部 + IIFE 占位），直接在编辑器里改源码即可。
- **代码编辑器**：基于 [Monaco Editor](https://microsoft.github.io/monaco-editor/)（VS Code 同款内核），资源打进 app bundle（`Resources/Monaco/`），App 启动时本地 `loadFileURL` 加载，**不依赖 CDN**。行号、语法高亮、Tab 缩进、撤销重做、多光标、查找替换、括号匹配、自动闭合括号都开箱即用。
- **自动元数据提取**：保存时从源码头部 `// ==UserScript== ... // ==/UserScript==` 块解析 `@name` `@version` 等字段，导航栏标题和列表自动同步。`name` 不会再有独立输入框。
- **启用 / 禁用**：列表右侧 UISwitch 切换。**所有启用的脚本注入到所有加载的页面和 iframe**（`@match` 目前不生效）。
- **删除**：左滑删除。
- **错误隔离**：每个脚本被 IIFE + try/catch 包一层，脚本 throw 不会拖垮整个 WebView，错误打到 console。

源码与元数据都落在沙箱 `Documents/scripts/`：

```
Documents/scripts/
  index.json     // [{id, name, version, source, enabled, createdAt, updatedAt, marketplace?}]
  <id>.js        // 每个脚本独立落盘（可读副本）
Documents/marketplace/
  sources.json   // 已订阅的插件源、ETag / Last-Modified 等
Library/Caches/Marketplace/manifests/
  <source-uuid>.json  // 最近一次校验通过的 manifest 缓存
Library/Caches/Marketplace/release-history/
  <source-uuid>/<plugin-hash>.json  // 远程历史版本缓存（仅远程层）
```

`index.json` 里的 `source` 才是注入数据源；只改 `<id>.js` 不会改变已安装脚本的注入内容。老 index 没有 `version` 或 `marketplace` 字段时按 nil 解码，向后兼容。`marketplace` 保存 `sourceID`、`sourceName`、`pluginID`、`installedVersion`、`packageSHA256`、`baseSourceHash` 和跳过更新标记，用于更新匹配、来源展示与本地修改检测。日期新写入使用 ISO 8601 字符串，读取时兼容 epoch 秒和旧版 reference-date 数字。

## 脚本市场

设置页顶部「脚本市场」支持订阅多个静态源。源只需要一个 HTTPS 上的 `marketplace.json`，插件本体是 `.user.js`；GitHub Raw、GitHub Pages、Release 资产或任意静态文件服务都可以托管。

- 多源身份是 `(manifest.id, plugin.id)`；不同源的同名插件互不影响。
- 添加源时固定 manifest `id`；后续刷新如果 ID 变化会拒绝，避免来源被接管。
- 下载强制 HTTPS；DEBUG 额外允许 `localhost` / `127.0.0.1` 的 HTTP 调试源。
- 每个安装包必须声明 SHA-256，下载后校验；manifest 和脚本有大小限制。
- 支持 ETag / Last-Modified 条件请求；离线时仍可浏览缓存清单。
- 添加或刷新订阅源时，manifest 请求会自动追加毫秒级 `timestamp` 参数绕过 CDN 缓存；已保存的源 URL 不变，原有查询参数和 fragment 会保留。
- 「脚本市场」首页显示已订阅来源；没有来源时可直接在空状态页添加。点某个来源进入它的插件列表，下拉刷新或左滑来源可刷新。
- 「我的脚本」显示友好来源名、当前版本和更新状态；有更新时可直接点「更新」进入详情，或点「详情」查看插件。已是最新时不显示冗余的“已安装”。
- 新安装脚本默认关闭；更新/切换版本保留脚本 ID、创建时间和启用状态。
- 插件详情展示当前版本信息；「历史版本」独立页面展示全部发布记录的日期、说明、兼容性及安装标记，可安装旧版或降级。
- 如果用户改过源码，更新/降级时可选择**覆盖本地修改**、**保留当前版本**或**另存为独立脚本**。
- `requiredNativeAPIs`（如 `cookie.get`）和 `minAppVersion` 只用于兼容性检查与披露，**不是权限控制**。

最小 manifest：

```json
{
  "schemaVersion": 1,
  "id": "com.example.userscripts",
  "name": "Example Scripts",
  "plugins": [
    {
      "id": "hello",
      "name": "Hello",
      "version": "1.0.0",
      "description": "Prints a greeting",
      "downloadURL": "plugins/hello-1.0.0.user.js",
      "sha256": "<64-hex>",
      "size": 317,
      "requiredNativeAPIs": []
    }
  ]
}
```

当前发布版本始终由插件顶层的 `version`、`downloadURL`、`sha256`、`size`、`releaseNotes` 等字段描述。需要保留旧版本时，可增加可选的 `releasedAt` 和 `releaseHistory`：

```json
{
  "releasedAt": "2026-12-10T10:00:00Z",
  "releaseHistory": [
    {
      "version": "1.0.0",
      "releasedAt": "2026-12-01T10:00:00Z",
      "releaseNotes": "初始版本",
      "downloadURL": "plugins/hello-1.0.0.user.js",
      "sha256": "<64-hex>",
      "size": 317,
      "minAppVersion": null,
      "requiredNativeAPIs": []
    }
  ]
}
```

- `releaseHistory` 建议只列旧版本；如果也包含当前版本，相同 `version + sha256` 会自动去重，并以顶层当前条目为准。
- 同一版本的不同 SHA-256 包会作为不同记录保留，并用短 hash 区分。
- 每个历史版本单独检查 `minAppVersion` 和 `requiredNativeAPIs`；缺失表示无额外要求。无效历史条目会被跳过，不影响当前插件显示。
- 这些都是 schema 1 的可选附加字段，旧版 App 会忽略它们。历史包及其 URL 需要长期保留，否则用户无法安装或回滚。
- 回滚到历史版本不会自动跳过当前远程更新；如果此前没有手动跳过，市场会继续提示可更新到当前版本。

历史版本较多时，可以在插件条目里增加可选的 `releaseHistoryURL`，把记录放到独立 JSON：

```json
"releaseHistoryURL": "https://example.com/plugins/hello/release-history.json"
```

该 URL 指向的文档推荐使用以下结构；`releases` 也可换成 `releaseHistory`，或直接在根节点放版本数组：

```json
{
  "schemaVersion": 1,
  "pluginID": "hello",
  "releases": [
    {
      "version": "1.0.0",
      "releaseNotes": "初始版本",
      "downloadURL": "hello-1.0.0.user.js",
      "sha256": "<64-hex>",
      "size": 317,
      "requiredNativeAPIs": []
    }
  ]
}
```

- 打开「历史版本」页时才请求该 URL，不影响市场列表加载；可下拉刷新。
- 远程 release 的相对 `downloadURL` 以**历史文档的最终 URL** 为基准；当前顶层和内联 `releaseHistory` 的相对 URL 仍以 manifest 为基准。
- 合并优先级是当前顶层 > 内联 `releaseHistory` > 远程历史，仍按 `version + sha256` 去重。
- 远程历史会缓存到 `Caches/Marketplace/release-history/`，请求失败时保留当前、内联和缓存记录；脚本安装包本身不会缓存，离线时不能下载/安装。
- `pluginID` / `schemaVersion` 存在时必须匹配；无效单条记录会被跳过，但非空数组若没有任何有效条目会报错。

发布时在每次脚本变化后更新 `version`、`sha256` 和 `size`，并尽量使用不可变的版本化下载 URL。`sha256` 只能验证下载内容与清单一致，不能证明源或作者可信。

### Monaco 编辑器说明

- **Worker 限制**：WKWebView 加载 `file://` 资源时不能创建 Web Worker，所以 Monaco 在我们这里跑在主线程（`MonacoEnvironment.getWorker = () => null`）。代价是 TS/JSON/HTML 智能提示不可用，**JS 语法高亮正常**（Monarch tokenizer 同步执行）。用户脚本只需要 JS 编辑，这恰好是合适的取舍。
- **裁剪策略**：vendor 进项目的 Monaco 只保留了 `loader.js` + `editor.main.js` + `basic-languages/javascript/`，外加英文 NLS（约 4 MB）。TypeScript/JSON/CSS/HTML 这些带 worker 的语言服务整包砍掉。
- **升级 Monaco**：在 skill 仓库的 `template/` 目录运行 `bash ../scripts/monaco-bundler.sh [version]`，默认 0.45.0。脚本会 `npm pack`、解压、裁剪、写入 `WebViewPreview/Resources/Monaco/`，然后再跑 `xcodegen generate` 让 Xcode 重新认识资源。

## 目录

Swift 代码按职责拆成 5 个子目录（xcodegen `path: WebViewPreview` 递归包含，子目录自动映射成 Xcode groups）。

```
.
├── project.yml                      xcodegen 配置（含 WebViewPreviewTests）
├── example/                         测试用 userscript（仅 skill 开发时手动注入；不会自动跑）
│   └── *.user.js
├── WebViewPreview/
│   ├── App/                         App 生命周期 + Config
│   │   ├── AppDelegate.swift
│   │   ├── SceneDelegate.swift
│   │   └── Config.swift             targetURL（被 skill 改写）
│   ├── WebView/                     WKWebView 容器（纯 plumbing，~200 行）
│   │   └── WebViewController.swift  核心：WKWebView + 导航栏 + 返回/刷新 + 齿轮入口
│   ├── NativeExtensions/            $app 插件系统
│   │   ├── AppNativePlugin.swift    插件协议 + AppNativeReply
│   │   ├── AppNativeRegistry.swift  注册表 + shim builder + dispatch + handler
│   │   └── CookieBridge.swift       $app.cookie 插件实现（跨域 cookie 桥）
│   ├── UserScripts/                 用户脚本（油猴风格）运行时
│   │   ├── Script.swift                 数据模型（含油猴默认模板）
│   │   ├── MarketplaceInstallation.swift 安装来源 / 版本 / 本地修改哈希
│   │   ├── ScriptMetadata.swift         油猴头部注释解析
│   │   ├── ScriptStore.swift            持久化（Documents/scripts/index.json + <id>.js）
│   │   ├── ScriptInjector.swift         IIFE + try/catch 包装
│   │   ├── BuiltinScripts.swift         内置脚本虚拟列表（source 从 bundle 读）
│   │   ├── SettingsViewController.swift 脚本列表 + 脚本市场入口
│   │   ├── ScriptEditorViewController.swift 脚本编辑器（Monaco + 元数据自动提取）
│   │   └── CodeEditorView.swift         WKWebView + Monaco 桥
│   ├── Marketplace/                 多源脚本市场
│   │   ├── MarketplaceModels.swift      manifest / source / 错误 / 哈希
│   │   ├── SemanticVersion.swift        版本比较 + App/API 兼容性
│   │   ├── MarketplaceClient.swift      HTTPS、条件 GET、大小限制
│   │   ├── MarketplaceStore.swift       源管理、缓存、安装/更新/skip
│   │   ├── MarketplaceUpdateState.swift 更新状态机
│   │   ├── MarketplaceViewController.swift 单个来源的插件列表 / 搜索
│   │   ├── MarketplaceSourcesViewController.swift 市场首页 / 来源订阅管理
│   │   ├── PluginDetailViewController.swift 当前版本详情 / 安装 / 更新冲突
│   │   └── ReleaseHistoryViewController.swift 历史版本记录 / 旧版安装与降级
│   ├── Resources/Monaco/
│   │   ├── editor.html              Monaco 宿主页
│   │   └── js/vs/...                Monaco AMD bundle（裁剪后 ~4 MB）
│   ├── Resources/Scripts/
│   │   └── vconsole.user.js         内置 JS 源（BuiltinScript 读它）
│   ├── Info.plist
│   └── Assets.xcassets/
│       ├── AppIcon.appiconset/
│       ├── Back.imageset/           返回按钮图标
│       ├── Refresh.imageset/        刷新按钮图标
│       └── AccentColor.colorset/
├── WebViewPreviewTests/             SemVer / manifest / 更新状态 / ScriptStore 测试
└── README.md
```

## 测试插件

`example/` 根目录下的 `*.user.js` 是开发 skill / native 扩展时的端到端测试脚本，**不会自动跑**。手动注入到 App 沙箱 `Documents/scripts/`（skill 仓库中运行 `bash ../scripts/install-test-scripts.sh`），在 Settings → 用户脚本 里打开开关后，断言结果打到 Xcode console 或 Safari Web Inspector。

## 测试

纯逻辑测试位于 `WebViewPreviewTests/`：

```bash
xcodegen generate
xcodebuild test -project WebViewPreview.xcodeproj \
  -scheme WebViewPreview \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro'
```

脚本市场的添加来源、安装、更新、历史版本和删除来源需要使用兼容 schema 1 的真实静态源手动验收。DEBUG 版 App 可使用 `127.0.0.1` 的回环 HTTP 源；真机请使用 HTTPS 托管。

## Bundle / 签名

`project.yml` 里 `PRODUCT_BUNDLE_IDENTIFIER` / `PRODUCT_NAME` / `DEVELOPMENT_TEAM` 是这个 skill 模板的默认值。改为你自己的：

```yaml
PRODUCT_BUNDLE_IDENTIFIER: com.yourco.yourapp
PRODUCT_NAME: YourAppName
DEVELOPMENT_TEAM: ABCDE12345
```

`MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` 是 build 号，会被 `Info.plist` 通过 `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` 引用，改一处即可。

## 注意

- iOS deployment target: 15.0（Xcode 16 起步）
- 启动页用 `UILaunchScreen`（iOS 13+ 标配，无 storyboard）
- 强制 light mode（`Info.plist` 里 `UIUserInterfaceStyle: Light`）
- `Info.plist` 已开 `NSAllowsArbitraryLoads` + `NSAllowsLocalNetworking`，HTTP localhost 可直连
