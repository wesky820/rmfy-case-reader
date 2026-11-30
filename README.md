# 人民法院案例库阅读器（rmfy-case-reader）

<p>
  <img src="https://img.shields.io/badge/Platform-macOS%2014%2B%20%7C%20Windows%2010%2F11%20%7C%20iOS%20%26%20iPadOS%2017%2B-111827" alt="Platform: macOS 14+ | Windows 10/11 | iOS & iPadOS 17+">
  <img src="https://img.shields.io/badge/Built--in%20Cases-5%2C652-1D4ED8" alt="Built-in Cases: 5,652">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A" alt="License: MIT"></a>
  <a href="https://github.com/wesky820/rmfy-case-reader/releases"><img src="https://img.shields.io/github/v/release/wesky820/rmfy-case-reader?label=Release" alt="Release"></a>
</p>

一款覆盖 **macOS 14+**、**Windows 10/11** 与 **iOS / iPadOS 17+** 的跨平台人民法院案例库与法律裁判文书精读应用。界面布局与纸面阅读质感借鉴经典判例阅读器 **Case Viewer**，针对中国司法案例数据结构、中文裁判文书版式、多条文法条引注与原文级法律检索深度定制：

- **三端统一体验**：macOS 与 iOS / iPadOS 采用原生 `SwiftUI + WKWebView + SQLite FTS5` 构建；Windows 采用 `Electron + 纯 WASM SQLite FTS5` 构建，零 C++ 本地编译依赖，三端共用同一套纸面级中文文书排版与批注引擎。
- **开箱即用**：内置清洗去重后的 **5,652 篇**人民法院案例库参考案例与最高人民法院指导性案例（共 **90,958 个**结构化段落），首次启动自动完成本地解压建库与全文索引，离线即可秒级检索。
- **本地与隐私优先**：文书检索、高亮与批注全部保存在本机 SQLite 数据库；AI 接口密钥与可选扩展凭证均通过系统级安全机制加密存储（macOS / iOS 钥匙串 Keychain、Windows DPAPI `safeStorage`），零遥测、零明文落盘。

<p align="center"><img src="docs/promo-preview.gif" width="100%" alt="人民法院案例库阅读器 宣传预览"></p>

🎬 [点击下载 / 观看 1080p 60fps 有声高清宣传片 (MP4)](https://github.com/wesky820/rmfy-case-reader/releases/download/v0.4.0/rmfy-case-reader-Promo-1080p.mp4)

---

## 内置案例库概览

应用内置种子库（`Resources/seed_cases.sqlite.gz`）已按官方入库编号规范化去重并准确归类，同时支持随时导入增量案例库目录（含 `law2.db` 或分类文件夹，自动关联 `_pdf` 官方样张）以及单篇外部裁判文书（`PDF / DOCX / DOC / RTF / TXT / Markdown`）：

| 案件分类 | 内置篇数 | 说明 |
| :--- | ---: | :--- |
| **民事** | 2,377 | 含合同、公司、物权、知识产权、婚姻家事、劳动争议等二级案由 |
| **刑事** | 2,161 | 按具体罪名归类，完整提取裁判要旨、基本案情与裁判理由 |
| **行政** | 628 | 行政处罚、行政许可、行政协议、政府信息公开等行政争议 |
| **执行 / 执行实施** | 411 | 执行异议、执行复议及执行实施典型参考案例 |
| **国家赔偿** | 52 | 刑事赔偿、司法赔偿与行政赔偿决定 |
| **调解** | 23 | 诉前与诉中多元解纷典型调解案例 |
| **合计** | **5,652** | 其中包含最高人民法院 **指导性案例 279 篇**（独立徽章与筛选） |

---

## 核心功能

### 1. 案例级多维检索引擎（搜案例，而非搜 PDF 碎片）
- **一案一卡聚合排序**：基于 SQLite `FTS5` 多列索引与 `BM25` 字段权重（标题 / 案由罪名 / 关键词 / 裁判要旨 / 关联法条 / 正文说理），杜绝传统 PDF 阅读器将同一篇文书拆成数十条碎片的问题。
- **多词组合与法条直搜**：支持空格多词交集检索（如 `诈骗 从犯 退赔`、`公司人格否认 连带责任`）、1–2 字高频法律概念速查（如 `自首`）以及连写法条自动拆解（如直接输入 `民法典第465条` 或 `刑法第二百六十四条`）。
- **多维交叉过滤**：支持一级案件性质胶囊切换、二级高频案由/罪名动态过滤、限定检索字段范围（全部字段 / 裁判要旨 / 罪名·案由·关键词 / 关联法条 / 标题·案号·法院）及按默认相关度 / 最新入库 / 最新裁判日期排序。

### 2. 纸面级中文排版与免隐藏侧栏边注
- **专业中文排版**：适配 macOS / iOS 与 Windows 中文字体栈（宋体 `Songti SC / SimSun`、苹方/微软雅黑 `PingFang SC / Microsoft YaHei`、楷体、仿宋、黑体）；字号（13–28px）、行距、版心宽度、首行缩进与段落序号（`¶`）实时可调；支持**跟随系统深浅色**及素白、暖米、夜读四套纸面主题。
- **结构化案例头与导读栏**：自动呈现案件性质语义徽章、入库编号、审理法院、【裁判要旨】高亮提要框与可点击关键词胶囊；导读检查器一键定位篇章目录、关联法条与历审裁判。
- **纸面右侧段落对齐边注**：桌面端正文划词即可四色高亮（黄/绿/蓝/粉）或撰写批注，边注卡片在纸面右侧与对应段落像素级对齐，**即使左右侧边栏同时展开也能自适应并排显示**；移动端与窄屏自动切换为段落内嵌批注卡片与防遮挡触控选区工具栏；支持一键导出含批注的 Markdown 研读笔记。
- **同案并排对照阅读**：一键开启双栏对照模式，自动匹配同案由案例并支持滚动联动对比。

### 3. 智能法律引注引擎（支持并列多条文）
- 自动识别并着色正文及关联索引中的**法律法规条文**、**关联案号**、**司法解释文号**与**指导性案例编号**。
- **并列多条文独立解析**：针对文书中常见的 `《中华人民共和国民法典》第7条、第465条、第509条` 等连续并列写法，逐条独立继承并挂载法规上下文，点击后置条文同样可精准定位与反查本库全部同法条案例。
- **复制带标准引注**：划词点击「复制带引注」，自动生成可直接粘贴至代理词或论文的规范引文格式（含案号/入库编号与段落号）。

### 4. 桌面常驻与跨应用全局速查（macOS `⌥⌘K` / Windows `Alt+Ctrl+K`）
- **macOS 菜单栏常驻**：支持顶部菜单栏 Popover、纯菜单栏无 Dock 模式、全局热键 **`⌥⌘K`** 悬浮速查窗及系统右键「服务」（`在人民法院案例库中检索`）。
- **Windows 系统托盘常驻**：支持系统托盘图标常驻、关闭主窗口最小化至托盘，以及跨任意应用（Word、WPS、浏览器）按下 **`Alt+Ctrl+K`** 即刻呼出 Spotlight 式悬浮速查窗，回车直达精读或一键复制【裁判要旨】。
- **iPadOS & iOS 原生自适应交互**：iPad 采用三栏 `NavigationSplitView` 大屏工作台；iPhone 采用全屏沉浸阅读 + 多档位原生底部抽屉（`导读 / 批注 / AI 研读 / 纸面排版 / 北大法宝 MCP`），支持系统「文件」App 导入与 `ShareLink` 导出。

### 5. 多服务商通用 AI 原文精读问答（可选）
- **不绑定单一模型厂商**，三端统一内置 10 类主流与本地预设：
  - **OpenAI 兼容通用接口（自定义）**：支持 OpenAI、OpenRouter、OneAPI / NewAPI 等任意兼容接口 `Base URL` 与自定义模型名
  - **Anthropic Claude**（原生 `/v1/messages` 流式协议）
  - **Google Gemini**（兼容 OpenAI 流式接口与原生接口）
  - **国内主流与推理模型**：DeepSeek、Kimi（Moonshot）、通义千问（阿里云百炼）、智谱 GLM、硅基流动 SiliconFlow、火山方舟 · 豆包
  - **本地大模型（免 API Key）**：原生支持 **Ollama / LM Studio**（`http://127.0.0.1:11434/v1`），一键拉取本机已安装模型列表
- **严格锚定文书原文**：流式输出答案与推理思考过程（`reasoning_content` 折叠展示），每条结论自动生成可点击的 **「第 N 段」** 原文依据定位胶囊。

### 6. 北大法宝 MCP 扩展接入（可选，自备凭证）
- 如拥有[北大法宝 MCP 平台](https://mcp.pkulaw.com)凭证，可在应用「设置」中填入 `Authorization Token` 开启扩展能力（默认未配置、完全静默，不影响任何本地功能）：
  - 点击正文任一法条（含并列后置条文）即时查看现行有效条文原文与时效标记；
  - 点击历审/关联案号或打开法宝工作台（macOS `⇧⌘P` / Windows `Ctrl+Shift+P` / iOS 顶部工具栏），通过三级全文联查机制（`get_document_content` → 案例结构化全段正文 → 语义类案全文）直接精读裁判全文，并支持**一键导入本库精读**。

---

## 下载与安装指南（v0.4.0）

前往 [**GitHub Releases 页面**](https://github.com/wesky820/rmfy-case-reader/releases) 按操作系统下载对应安装包：

| 平台 | 发布产物文件名 | 适用系统与形态 |
| :--- | :--- | :--- |
| **macOS** | `rmfy-case-reader-macOS.zip` | macOS 14.0+ 原生应用包（`.app`） |
| **Windows（安装版）** | `rmfy-case-reader-Windows-Setup.exe` | Windows 10 / 11（x64）NSIS 向导安装包，支持自选安装目录与桌面/开始菜单快捷方式 |
| **Windows（绿色便携版）** | `rmfy-case-reader-Windows-Portable.exe` | Windows 10 / 11（x64）免安装单文件便携版，双击即用 |
| **iOS / iPadOS** | `rmfy-case-reader-iOS.ipa` | iOS / iPadOS 17.0+ 自适应通用包（免付费证书构建，支持自签或巨魔安装） |

### 1. macOS 安装与使用（`rmfy-case-reader-macOS.zip`）
1. 下载并解压 `rmfy-case-reader-macOS.zip`，将 **`人民法院案例库阅读器.app`** 拖入 `/Applications`（应用程序）文件夹。
2. 因开源构建未附加付费 Apple Developer 公证签名，首次打开若提示「无法验证开发者 / 已损坏」，在终端执行以下命令移除隔离属性后即可正常打开：
   ```bash
   xattr -cr "/Applications/人民法院案例库阅读器.app"
   ```
3. 启动后可使用 `⌥⌘K` 随时跨应用呼出全局速查窗，或在「设置 (`⌘,`)」中开启菜单栏常驻模式。

### 2. Windows 安装与使用（`Setup.exe` / `Portable.exe`）
- **方式 A — 标准安装版（`rmfy-case-reader-Windows-Setup.exe`）**：双击运行安装向导，可自由选择安装路径，自动创建「人民法院案例库阅读器」桌面及开始菜单快捷方式，适合日常办公主力机。
- **方式 B — 免安装便携版（`rmfy-case-reader-Windows-Portable.exe`）**：无需管理员权限与安装步骤，放到任意目录或移动硬盘双击即可运行，首次启动自动在本地用户目录解压初始化 5,652 篇案例库。
- **常驻托盘与全局速查**：点击窗口关闭按钮默认最小化到右下角系统托盘（可通过托盘右键菜单彻底退出）；在任意软件中按下 **`Alt+Ctrl+K`** 即可呼出悬浮速查窗检索案例并一键复制【裁判要旨】。
  > 若首次运行弹出 Windows SmartScreen 提示，点击「更多信息」→「仍要运行」即可。

### 3. iOS / iPadOS 安装与使用（`rmfy-case-reader-iOS.ipa`）
应用原生适配 **iPad 三栏分屏精读**（支持横竖屏切换与双栏同案对照）与 **iPhone 单手沉浸阅读**（底部抽屉随时切换导读、批注、AI 研读与排版设置）。由于开源仓库不包含商业企业分发证书，`rmfy-case-reader-iOS.ipa` 为免签名（Ad-hoc）构建包，可通过以下任一方式安装到真机：
- **方式 A — 自签工具安装（推荐普通设备）**：使用 [**AltStore**](https://altstore.io)、[**SideStore**](https://sidestore.io) 或 [**Sideloadly**](https://sideloadly.io)，用个人免费 Apple ID 对 `rmfy-case-reader-iOS.ipa` 签名侧载至 iPhone / iPad（首次安装后在「设置 → 通用 → VPN 与设备管理」中信任个人开发者证书）。
- **方式 B — TrollStore 巨魔直装**：支持 TrollStore 的系统版本可直接导入 `rmfy-case-reader-iOS.ipa` 永久安装。
- **方式 C — Xcode 源码直装真机**：在 Mac 上通过 `XcodeGen` 生成工程后配置个人 Apple ID Team 直接编译运行至连接的 iPhone / iPad（详见下方源码构建章节）。

---

## 从源码编译运行

```bash
git clone https://github.com/wesky820/rmfy-case-reader.git
cd rmfy-case-reader
```

### 1. macOS（Xcode Command Line Tools / Swift 5.9+）
```bash
# 编译 Release 二进制并组装 dist/人民法院案例库阅读器.app（自动打包内置种子库）
bash scripts/build.sh release

# 一键安装到 /Applications 并启动应用
bash scripts/install.sh
```

### 2. Windows / 跨平台 Electron 桌面端（Node.js 22.12+）
```bash
cd windows

# 安装依赖（自动将 ../Web/ 同步至 windows/app-web/）
npm ci

# 运行开发态桌面端
npm start

# 运行全量单元测试与无头 Electron + WebKit 桥接端到端测试
npm test

# 打包 Windows x64 NSIS 安装包与 Portable 便携版至 windows/dist/
npm run dist:win
```

### 3. iOS / iPadOS（Xcode 16+ & XcodeGen）
```bash
# 安装 XcodeGen（如尚未安装）
brew install xcodegen

# 方式一：一键生成 Xcode 工程、校验模拟器与真机编译并输出 dist/rmfy-case-reader-iOS.ipa
bash ios/build-ipa.sh

# 方式二：生成 Xcode 工程后用 Xcode 打开，选择个人 Team 直接真机调试/安装
xcodegen generate --spec ios/project.yml --project ios
open ios/CaseReaderIOS.xcodeproj
```

---

## 桌面端快捷键一览

| 功能说明 | macOS 快捷键 | Windows 快捷键 |
| :--- | :--- | :--- |
| 跨应用呼出 / 收起全局案例速查悬浮窗 | `⌥⌘K` | `Alt+Ctrl+K` |
| 展开左侧栏并聚焦全库案例检索框 | `⇧⌘F` | `Ctrl+Shift+F` |
| 打开北大法宝 MCP 全文检索与精读工作台 | `⇧⌘P` | `Ctrl+Shift+P` |
| 当前案例文内精确查找 / 下一个 / 上一个 | `⌘F` / `⌘G` / `⇧⌘G` | `Ctrl+F` / `Enter` / `Shift+Enter` |
| 导入单篇法律文书 / 导入案例库目录 | `⌘O` / `⇧⌘O` | 工具栏「导入」菜单 |
| 显示或隐藏左侧案例导航栏 / 右侧导读检查器 | `⌃⌘S` / `⌥⌘I` | 工具栏左右侧栏切换按钮 |
| 放大 / 缩小阅读器正文字号 | `⌘+` / `⌘-` | `Ctrl+=` / `Ctrl+-` |
| 导出当前案例及批注为 Markdown / 打印文书 | `⇧⌘E` / `⌘P` | `Ctrl+Shift+E` / `Ctrl+P` |
| 打开偏好设置（AI 接口 / 法宝 MCP / 常驻模式） | `⌘,` | `Ctrl+,` |

---

## 目录结构

```text
rmfy-case-reader/
├── .github/workflows/
│   └── release.yml                      # 三端并行构建与 GitHub Release 自动发布工作流
├── Package.swift                        # SwiftPM 工程配置（macOS & iOS 共享核心，零外部依赖）
├── Resources/
│   ├── Info.plist                       # macOS 应用配置与系统右键服务声明
│   └── seed_cases.sqlite.gz             # 清洗去重后的 5,652 篇入库案例种子库（90,958 段落）
├── Sources/CaseReaderCN/
│   ├── App.swift                        # 应用入口、跨平台全局状态（AppState）与桌面菜单命令
│   ├── Views.swift                      # macOS 三栏主界面、导读面板、AI 面板与设置弹窗
│   ├── MenuBar.swift                    # macOS 菜单栏 Popover、Carbon 全局热键与速查窗
│   ├── IOSApp.swift                     # iOS / iPadOS 独立应用入口与文件导入处理
│   ├── IOSViews.swift                   # iPad 三栏分屏、iPhone 导航栈与多档位底部功能抽屉
│   ├── Models.swift                     # 案例分类推断、段落与批注核心数据模型
│   ├── Store.swift                      # SQLite 存储、zlib 流式解压建库与 FTS5 多维检索引擎
│   ├── CaseLibraryParser.swift          # 人民法院案例库结构化字段解析器
│   ├── CaseLibraryImporter.swift        # 案例库目录（含 law2.db 与样张 PDF）批量同步去重器
│   ├── Ingest.swift                     # PDF / 纯 Swift+zlib DOCX / DOC / RTF / TXT / MD 解析
│   ├── Citations.swift                  # 中文法条（含并列多条文）与案号引注识别引擎
│   ├── HTMLBuilder.swift                # 结构化文书至纸面排版 HTML 渲染器
│   ├── CasePDFView.swift                # 官方样张 PDF 查看器
│   ├── Compare.swift                    # 左右分栏同案对照阅读状态与视图
│   ├── AI.swift                         # 10 类服务商通用流式 AI 客户端与系统钥匙串存储
│   ├── PKULawMCP.swift                  # 北大法宝 MCP 三级全文联查客户端（可选）
│   └── LawTarget.swift                  # 国家法律法规数据库等外部检索链接构造
├── Web/
│   ├── reader.html                      # 三端共享阅读器画布骨架
│   ├── reader.css                       # 纸面中文排版、四套主题、桌面对齐边注与移动端响应式样式
│   └── reader.js                        # 划词高亮、边注定位、引注浮层、触控选区与文内查找交互
├── windows/
│   ├── package.json                     # Electron + electron-builder（NSIS & Portable）工程配置
│   ├── src/                             # 主进程、WASM SQLite FTS5、法条解析、AI 流式与法宝客户端
│   ├── renderer/                        # Windows 三栏桌面界面与 Alt+Ctrl+K 悬浮速查窗
│   ├── scripts/                         # Web 资源同步与图标生成脚本
│   ├── assets/                          # Windows 多尺寸应用图标（icon.ico / tray-icon.png）
│   └── test/                            # 核心检索单元测试与无头 Electron 端到端测试
├── ios/
│   ├── project.yml                      # XcodeGen 工程声明（iOS / iPadOS 17.0+）
│   ├── Info.plist                       # iOS 应用权限、文档类型与多窗口方向配置
│   ├── Assets.xcassets/                 # iOS / iPadOS 应用图标资产
│   └── build-ipa.sh                     # 模拟器/真机编译校验与免签名 .ipa 打包脚本
├── docs/
│   ├── promo-preview.gif                # GitHub README 演示动画预览
│   └── promo-poster.png                 # 1080p 宣传片高清封面海报
├── promo/
│   ├── scene.html                       # 1080p60 六幕式宣传片确定性时间轴渲染画布
│   ├── generate_audio.py                # 毡音钢琴和弦、按键声与界面泛音音效合成脚本
│   └── render.js                        # 无头逐帧渲染与 FFmpeg H.264/AAC 合成管线
└── scripts/
    ├── build.sh                         # macOS Release 编译与 .app 签名打包脚本
    └── install.sh                       # macOS 本地一键替换安装脚本
```

---

## 数据存储与隐私说明

- **本地数据路径**（存放全文索引、个人高亮批注及增量导入文书，重置时删除对应目录即可）：
  - **macOS**：`~/Library/Application Support/CaseReaderCN/library.sqlite`
  - **Windows**：`%APPDATA%\rmfy-case-reader\library.sqlite`
  - **iOS / iPadOS**：应用沙盒 `Application Support/CaseReaderCN/library.sqlite`
- **凭证安全**：所有 AI 服务商 API Key 与北大法宝 MCP Token 均加密保存在操作系统安全存储中（macOS / iOS 使用系统 `Security` 钥匙串框架，Windows 使用 Electron `safeStorage` DPAPI 加密），绝不写入明文配置文件；全端不包含任何统计或遥测代码。

---

## 开源协议与免责声明

本项目采用 [MIT License](LICENSE) 开源。应用内置及检索展示的司法案例与法规信息仅供法律实务检索、教学与学术研究参考，不构成任何正式法律意见。
