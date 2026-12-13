# ios-webview-preview 整体流程测试

`scripts/test-flow.sh` 跑能自动化的部分（构建、安装、注入验证、错误日志断言、截图）。点屏幕 / 键盘交互的部分需要人按本清单手验。

## 0. 一键跑

```bash
bash scripts/test-flow.sh
```

可选参数：
- `bash scripts/test-flow.sh <device-udid> <target-url>` — 指定设备和目标 URL。

跑完会在 `~/.ios-webview-preview/test-screenshots/` 产出：
- `01-main.png` — 主页（刚加载完）
- `02-main-after-injection.png` — 主页（注入完成后）
- `runtime.log` — App 进程日志
- `build.log` — 构建日志

脚本会做这些断言（失败会退出码 1）：
- 无 `uncaught Script error. :0`（说明 `loadFileURL` + file:// origin 生效）
- 无 `null is not an object (evaluating 'i.then')`（worker Promise 修对了）
- 无 `Could not create a sandbox extension`（无 worker 文件加载）
- 无 `unhandledrejection ... P.comments`（tokenization 不再挂掉）

## 1. 人工验收清单

跑完脚本后，**保持 App 在前台**，按顺序点：

| # | 操作 | 期望结果 |
|---|---|---|
| 1 | 看主页 | "Demo" 标题 + 刷新 + 齿轮按钮。页面渲染，**控制台能看到 `[hello] injected, version=1.0.0` 和 `[foo] running`**（注入生效） |
| 2 | 点齿轮 | 进「用户脚本」列表，能看到 **Hello World v1.0.0** 和 **Foo Bar v0.2.0** 两条，右侧 UISwitch 都是绿色启用态 |
| 3 | 点 `+` | 进编辑器，标题「New Script」，源码模板完整渲染 14 行，**JS 语法高亮**：注释绿、字符串红/绿、关键字蓝、标点棕 |
| 4 | tap 编辑器空白处 | 软键盘弹出，光标位置正确 |
| 5 | 敲 `console.log("hi from manual test");` | 字符逐个进入编辑器，**没有丢字符 / 重复字符**；光标跟随；行号正确递增 |
| 6 | 删掉几个字符再敲 | 编辑器正常更新，没有卡死 |
| 7 | 改 `@name` 为 `My Custom Script` | **导航栏标题实时变成「My Custom Script」**（metadata 自动提取） |
| 8 | 点「保存」 | 返回脚本列表，列表里多了一条 `My Custom Script` |
| 9 | 左滑 `My Custom Script` | 显示「删除」按钮 |
| 10 | 点「删除」 | 该条目消失 |
| 11 | 关掉 Foo Bar 的 UISwitch | 切到关（白色），**主页会 reload**（注入列表变化触发 `onChange`） |
| 12 | 进主页 | 重新加载，**控制台只剩 `[hello] injected`，看不到 `[foo] running`**（关掉的脚本不再注入） |
| 13 | 长按导航栏「Demo」标题 | 弹出 URL 修改 alert |
| 14 | 杀掉 App 再开 | 脚本列表里之前保存的脚本还在（持久化 OK） |

全部 ✓ 即整体流程通过。

## 2. 脚本市场验收

使用任意兼容 schema 1 的静态源；更新、历史版本和兼容性条目需要源提供相应数据。DEBUG 版可使用回环 HTTP，真机请使用 HTTPS。

| # | 操作 | 期望结果 |
|---|---|---|
| M1 | 首次进入「用户脚本 → 脚本市场」 | 默认显示来源列表和空状态；可点「添加插件源」或右上角 + 添加 URL |
| M2 | 添加一个真实静态源，再尝试重复添加 | 首次校验成功并显示插件数、来源 ID 和最近成功时间；重复 URL / manifest ID 被拒绝 |
| M3 | 进入来源并搜索、打开插件详情 | 只显示该来源的插件；当前版本、作者、简介、兼容性和 SHA-256 正常展示 |
| M4 | 安装一个脚本 | 安装前显示来源、版本和 API；成功后默认关闭。「我的脚本」显示友好来源名和版本，开关固定在右侧，「详情/更新」在开关左侧，不重复显示“已安装” |
| M5 | 启用脚本并返回主页 | 脚本按自身功能生效；开关和 WebView 注入正常 |
| M6 | 源提供新版本时更新；再修改源码后触发更新 | 保留脚本 ID、启用状态和创建时间；本地有修改时弹出覆盖 / 保留 / 另存选择；下载期间退出详情页，完成后仍会重新注入 |
| M7 | 源提供内联 `releaseHistory` 或 `releaseHistoryURL` 时进入「历史版本」 | 打开页面才请求远程历史；显示发布日期、说明和当前/已安装标记；可安装旧版或降级，并正确处理本地修改冲突。请求失败时保留缓存行，重启 App 后缓存仍可显示；删除来源会清理其历史缓存 |
| M8 | 删除来源后查看已安装脚本，再重新添加 | 脚本和编辑器仍可用；来源名快照保留但更新信息不可用；重新添加同 ID 来源后恢复匹配 |
| M9 | 把 `Documents/scripts/index.json` 改成非法 JSON 后进入设置 | 显示存储错误；开关、删除、保存均不覆盖原文件 |

> 注意：`test-flow.sh` 会 uninstall 并清空沙箱，市场安装记录也会被清掉。市场验收建议在基础流程跑完后单独进行，或在验收后重新跑一次干净流程。

## 3. 已知不影响功能的 UI 噪音

iOS Simulator 在「Connect Hardware Keyboard」模式下，会在屏幕右下角悬浮一个「Show Keyboard」按钮。这是**模拟器自身**的系统层 UI，App 代码拿不到，关掉路径：

```
Simulator 菜单 → I/O → Keyboard → 取消勾选 Connect Hardware Keyboard
```

快捷键 `⌘ Shift K`。

App 的 `NoAccessoryWebView` 已经屏蔽了键盘顶部那一排附件栏（地球键 / 听写键等），跟模拟器悬浮按钮是两回事。

## 4. 失败排查

| 现象 | 看哪里 |
|---|---|
| 主页白屏 / 加载失败 | `runtime.log` 里 `WebKit ... Loading` 段，看 navigation 是否到 `didNavigateWithNavigationDataShared` |
| 编辑器里打字不进 / 卡死 | `runtime.log` 里搜 `Script error` / `unhandledrejection`，应该都是 0 条 |
| 语法高亮不显示 | 截图 `01-main.png` 看不到编辑器（脚本列表里点 cell 才进）；编辑器里第一行是 `// ==UserScript==` 应该呈绿色 |
| 注入不生效 | 控制台应该看到脚本里的 `console.log`，没有的话检查列表页 UISwitch 是否都开着 |
| 持久化失效 | 进 `xcrun simctl get_app_container <udid> com.devzeng.yidingcheng data` 里的 `Documents/scripts/` 应该有 `<id>.js` 和 `index.json` |

## 5. 自动化增强（未来可加）

如果要把上面 14 步也自动化，需要：
- 给 App 加 URL scheme（如 `webviewpreview://show=settings`）
- `SceneDelegate` 监听 scheme → 走 `nav.pushViewController`
- 脚本里 `xcrun simctl openurl <udid> webviewpreview://show=editor` 触发跳转
- 文本输入可以用 `xcrun simctl io <udid> sendkeys`（目前不支持）或者装 `idb`（Facebook iOS Device Bridge）来做触控 / 键盘模拟

当前 14 步里 1、2 是跳转，3 是点 +，4-7 是编辑输入，11 是 UISwitch 切换 —— 主要瓶颈是触控模拟，不是代码问题。
