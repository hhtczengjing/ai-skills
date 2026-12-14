# AI Skills

我的日常技能市场（Claude Code / Agent Skills 格式），基于 GitHub 托管。市场名称为 `zengjing-daily-skills`，可在 Claude Code 中一键安装。

## 安装

在 Claude Code 中添加市场：

```
/plugin marketplace add hhtczengjing/ai-skills
```

按需安装单个技能：

```
/plugin install ios-webview-preview@zengjing-daily-skills
```

> 只添加了本市场时，插件名后的 `@zengjing-daily-skills` 可以省略。

### 更新

在终端中刷新市场清单，再更新已安装的插件：

```bash
claude plugin marketplace update zengjing-daily-skills
claude plugin update ios-webview-preview@zengjing-daily-skills
```

更新后重启 Claude Code 生效。也可以在 Claude Code 中输入 `/plugin`，通过交互界面管理插件。

> 其他遵循 Agent Skills 格式的客户端可直接克隆仓库：
>
> ```bash
> git clone https://github.com/hhtczengjing/ai-skills.git
> ```
>
> 然后把 `skills/` 下需要的技能目录加入 skills 路径。

## 技能清单

<!-- SKILLS-TABLE:START -->
| 技能 | 目录 | 分类 | 说明 |
|------|------|------|------|
| `drawio-designer` | `skills/drawio-designer` | diagram | 创建、编辑和管理 draw.io XML 图表，支持转换为 PNG，集成 AWS、K8s 及通用 IT 图标。当用户要求「画架构图」「画流程图」「生成 drawio 图」「修改 drawio 图」时使用。 |
| `ios-webview-preview` | `skills/ios-webview-preview` | ios | 当用户需要「预览 H5」「iOS 预览」「WebView 预览」「模拟器预览」本地 localhost 网页时使用。给定 URL，自动编译 iOS WebView App 并在指定模拟器上运行。支持 http/https，导航栏标题跟随网页 title，返回按钮支持 goBack。 |
| `tts-recording` | `skills/tts-recording` | media | 当用户需要「生成音频」「TTS 朗读」「把文字变成语音」「5 分钟录音」「播客样带」「学习材料朗读」时使用。基于 macOS `say` 命令生成 AIFF，可转 m4a（AAC）/ mp3 / wav，按目标时长精准裁剪——保证源音频 ≥ 目标时长，再从末尾精确裁剪到目标秒数。无主题时推荐 5 个常见主题（学习/科普/播客/AI 史/心理学），时长和格式均支持自定义输入。 |
<!-- SKILLS-TABLE:END -->

## 技能说明与依赖

各技能的完整用法见对应目录下的 `SKILL.md`。

### `drawio-designer`

通过直接编辑 XML 创建和维护架构图、流程图，内置布局与间距规则，并提供 AWS、Kubernetes 和通用 IT 图标查找及 PNG 导出。

- 导出 PNG 需要 draw.io CLI：`brew install --cask drawio`，也可使用 `drawio-batch`。
- 详细规则见 [SKILL.md](skills/drawio-designer/SKILL.md)。

### `ios-webview-preview`

在 iOS 模拟器中编译并运行 WebView 容器，用于预览 localhost 或在线 H5。支持导航栏标题跟随网页、返回时调用 `goBack`、长按标题修改 URL、`dd_full_screen=true` 全屏模式、vConsole，以及油猴风格用户脚本和脚本市场。

- 依赖：macOS、Xcode（建议 16+）、`xcodegen`（`brew install xcodegen`）和已启动的 iOS 模拟器。
- 容器、用户脚本与脚本市场协议见 [SKILL.md](skills/ios-webview-preview/SKILL.md) 和 [模板说明](skills/ios-webview-preview/template/README.md)。

### `tts-recording`

基于 macOS `say` 生成 AIFF，并转换为 m4a（AAC）/ mp3 / wav；可按目标时长从末尾精确裁剪，也支持只有主题时自动生成推荐内容。

- 依赖：macOS（`say`、`afconvert`、`afinfo`）、Python 3.9+；导出 MP3 时需要 `ffmpeg`（`brew install ffmpeg`）。
- 详细参数见 [SKILL.md](skills/tts-recording/SKILL.md)。

## 新增技能

1. 创建目录并复制模板：`mkdir -p skills/<name>`，然后 `cp templates/SKILL.md skills/<name>/SKILL.md`，填写 frontmatter 与正文。
2. 运行 `python3 scripts/generate-index.py` 同步 README 与 marketplace.json。
3. 运行 `python3 scripts/validate.py` 校验。
4. `git add . && git commit -m "feat: 添加 <name> 技能"`。

## 目录结构

```
.
├── skills/                  # 技能（一个技能一个目录）
│   └── <name>/
│       ├── SKILL.md         # 必需：含 frontmatter
│       ├── references/      # 可选：渐进式披露
│       ├── scripts/         # 可选：可执行脚本
│       └── assets/          # 可选：模板/数据
├── templates/SKILL.md       # 新建技能的模板
├── .claude-plugin/
│   └── marketplace.json     # Claude Code 插件市场清单（自动生成）
├── scripts/
│   ├── common.py            # 收集技能与路径的公共逻辑
│   ├── validate.py          # 校验技能结构
│   └── generate-index.py    # 从 skills/ 生成 README 表 + marketplace.json
├── AGENTS.md                # 开发约定
├── LICENSE                  # MIT
└── .github/workflows/       # CI 校验
```

## 维护命令

| 命令 | 作用 |
|------|------|
| `python3 scripts/validate.py` | 校验 frontmatter 与目录结构 |
| `python3 scripts/generate-index.py` | 同步 README 表与 marketplace.json |
| `python3 scripts/generate-index.py --check` | 只检查是否有漂移（CI 用） |

## 许可证

[MIT](LICENSE)
