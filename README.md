# 人民法院案例库阅读器（rmfy-case-reader）

<p>
  <img src="https://img.shields.io/badge/Platform-macOS%2014%2B-111827?logo=apple" alt="macOS 14+">
  <img src="https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white" alt="Swift 5.9+">
  <img src="https://img.shields.io/badge/%E5%86%85%E7%BD%AE%E5%85%A5%E5%BA%93%E6%A1%88%E4%BE%8B-5%2C652%20%E7%AF%87-1D4ED8" alt="5,652 Cases">
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-16A34A" alt="MIT License"></a>
  <a href="https://github.com/wesky820/rmfy-case-reader/releases"><img src="https://img.shields.io/github/v/release/wesky820/rmfy-case-reader?label=Release" alt="GitHub Release"></a>
</p>

一款原生 **macOS** 人民法院案例库与法律裁判文书精读应用（`SwiftUI` + `WKWebView` + `SQLite FTS5`）。界面布局与纸面阅读质感借鉴 macOS 经典判例阅读器 **Case Viewer**，针对中国司法案例数据结构、中文裁判文书版式、多条文法条引注与原文级法律检索深度定制。

- **开箱即用**：内置清洗去重后的 **5,652 篇**人民法院案例库参考案例与最高人民法院指导性案例（共 90,958 个结构化段落），首次启动自动完成本地建库与全文索引，离线即可秒级检索。
- **本地与隐私优先**：文书检索、高亮与批注全部保存在本机 SQLite 数据库；AI 接口密钥与可选扩展凭证均加密存储在系统钥匙串（macOS Keychain）。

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
- **多词组合与法条直搜**：支持空格多词交集检索（如 `诈骗 从犯 退赔`、`公司人格否认 连带责任`）以及连写法条自动拆解（如直接输入 `民法典第465条` 或 `刑法第二百六十四条`）。
- **多维交叉过滤**：支持一级案件性质胶囊切换、二级高频案由/罪名下拉过滤、限定检索字段范围（如仅搜【裁判要旨】或【关联法条】）及按入库/裁判日期排序。

### 2. 纸面级中文排版与免隐藏侧栏边注
- **专业中文排版**：内置宋体、苹方、楷体、仿宋、黑体五款字体；字号（13–28px）、行距、版心宽度、首行缩进与段落序号（`¶`）实时可调；支持**跟随系统深浅色**及素白、暖米、夜读四套纸面主题。
- **结构化案例头与导读栏**：自动呈现案件性质语义徽章、入库编号、审理法院、【裁判要旨】高亮提要框与可点击关键词胶囊；右侧导读检查器一键定位篇章目录、关联法条与历审裁判。
- **纸面右侧段落对齐边注**：正文划词即可四色高亮（黄/绿/蓝/粉）或撰写批注。边注卡片在纸面右侧与对应段落像素级对齐，**即使左右侧边栏同时展开也能自适应并排显示，无需隐藏侧边栏**；支持一键导出含批注的 Markdown 研读笔记。
- **同案并排对照阅读**：一键开启双栏对照模式，自动匹配同案由案例并支持滚动联动对比。

### 3. 智能法律引注引擎（支持并列多条文）
- 自动识别并着色正文及关联索引中的**法律法规条文**、**关联案号**、**司法解释文号**与**指导性案例编号**。
- **并列多条文独立解析**：针对文书中常见的 `《中华人民共和国民法典》第7条、第465条、第509条` 等连续并列写法，逐条独立挂载法规上下文，点击后置条文同样可精准定位与反查本库全部同法条案例。
- **复制带标准引注**：划词点击「复制带引注」，自动生成可直接粘贴至代理词或论文的规范引文格式（含案号/入库编号与段落号）。

### 4. 菜单栏常驻与跨应用全局速查（`⌥⌘K`）
- 支持顶部菜单栏图标常驻及**纯菜单栏模式**（隐藏程序坞 Dock 图标，随用随呼）。
- 在 Word、WPS、浏览器等任意应用中按下全局快捷键（默认 **`⌥⌘K`**，可在设置中切换），即刻呼出 Spotlight 式悬浮速查窗，回车直达精读或一键复制【裁判要旨】。
- 注册 macOS 系统级「服务」（`Services`）：在任意应用中选中文本 → 右键「服务」→ **在人民法院案例库中检索**。

### 5. 多服务商通用 AI 原文精读问答（可选）
- **不绑定单一模型厂商**，内置三大底层协议适配与 10 类主流/自定义预设：
  - **OpenAI 兼容通用接口（自定义）**：可自由配置 OpenAI、OpenRouter、OneAPI / NewAPI 等任意中转站 `Base URL` 与自定义模型名称
  - **Anthropic Claude**（原生 `/v1/messages` 流式协议）
  - **Google Gemini**（兼容 `/v1beta/openai` 与原生接口）
  - **国内主流与推理模型**：Kimi（Moonshot）、通义千问（阿里云百炼）、智谱 GLM、硅基流动 SiliconFlow、火山方舟 · 豆包、DeepSeek
  - **本地大模型（免 API Key）**：原生支持 **Ollama / LM Studio**（`http://127.0.0.1:11434/v1`），一键检测并拉取本机已安装模型
- **严格锚定文书原文**：所有回答均限定在当前案例原文范围内流式生成，支持推理模型思考过程折叠展示，每条结论自动生成可点击的 **「第 N 段」** 依据定位胶囊。

### 6. 北大法宝 MCP 扩展接入（可选，自备凭证）
- 如拥有[北大法宝 MCP 平台](https://mcp.pkulaw.com)凭证，可在 `设置 (⌘,)` 中填入自己的 `Authorization Token` 开启扩展能力（未配置时完全静默，不影响任何本地功能）：
  - 点击正文任一法条（含并列后置条文）即时查看现行有效条文原文与时效标记；
  - 点击历审/关联案号或按下 `⇧⌘P`，通过三级全文联查机制（`get_document_content` 全文接口 → 案例结构化全段正文 → 语义类案全文）直接在应用内精读裁判全文，并支持**一键导入本机案例库**进行高亮批注与 AI 研读。

---

## 安装与运行

### 环境要求
- **系统版本**：macOS 14.0（Sonoma）或更高版本
- **源码编译依赖**：Xcode Command Line Tools（Swift 5.9+）

### 方式一：直接下载安装包（推荐）
1. 前往 [**Releases 页面**](https://github.com/wesky820/rmfy-case-reader/releases) 下载最新版 `rmfy-case-reader-macOS.zip`。
2. 解压后将 **`人民法院案例库阅读器.app`** 拖入 `/Applications`（应用程序）文件夹。
3. 因开源构建未附加付费 Apple Developer 公证签名，首次打开若遇到 macOS 提示「无法验证开发者」，在终端执行以下命令移除隔离属性后即可正常打开：
   ```bash
   xattr -cr "/Applications/人民法院案例库阅读器.app"
   ```

### 方式二：从源码编译安装
```bash
git clone https://github.com/wesky820/rmfy-case-reader.git
cd rmfy-case-reader

# 编译 Release 二进制并组装 .app（自动打包内置 5,652 篇案例种子库）
bash scripts/build.sh release

# 安装到 /Applications 并启动应用
bash scripts/install.sh
```

---

## 快捷键一览

| 快捷键 | 功能说明 |
| :--- | :--- |
| `⌥⌘K` | 跨应用呼出 / 收起全局案例速查悬浮窗 |
| `⇧⌘F` | 展开左侧栏并聚焦全库案例检索框 |
| `⇧⌘P` | 打开北大法宝 MCP 全文检索与精读工作台 |
| `⌘F` / `⌘G` / `⇧⌘G` | 当前案例文内精确查找 / 下一个 / 上一个 |
| `⌘O` / `⇧⌘O` | 导入单篇法律文书 / 导入案例库目录 |
| `⌃⌘S` / `⌥⌘I` | 显示或隐藏左侧案例导航栏 / 右侧导读检查器 |
| `⌘+` / `⌘-` | 放大 / 缩小阅读器正文字号 |
| `⇧⌘E` / `⌘P` | 导出当前案例及批注为 Markdown / 打印文书 |
| `⌘,` | 打开偏好设置（AI 接口 / 法宝 MCP / 菜单栏模式） |

---

## 目录结构

```text
rmfy-case-reader/
├── Package.swift                        # SwiftPM 工程配置（零第三方外部依赖）
├── Resources/
│   ├── Info.plist                       # macOS 应用配置与系统右键服务声明
│   └── seed_cases.sqlite.gz             # 清洗去重后的 5,652 篇入库案例种子库
├── Sources/CaseReaderCN/
│   ├── App.swift                        # 应用入口、全局状态与菜单命令
│   ├── Views.swift                      # 三栏主界面、导读面板、AI 面板与设置弹窗
│   ├── MenuBar.swift                    # 菜单栏常驻 Popover、Carbon 全局热键与速查窗
│   ├── Models.swift                     # 案例分类推断、段落与批注核心数据模型
│   ├── Store.swift                      # SQLite 存储、种子库初始化与 FTS5 多维检索引擎
│   ├── CaseLibraryParser.swift          # 人民法院案例库结构化字段解析器
│   ├── CaseLibraryImporter.swift        # 案例库目录（含 law2.db 与样张 PDF）批量同步去重器
│   ├── Ingest.swift                     # PDF / DOCX / DOC / RTF / TXT / MD 外部文书解析
│   ├── Citations.swift                  # 中文法条（含并列多条文）与案号引注识别引擎
│   ├── HTMLBuilder.swift                # 结构化文书至纸面排版 HTML 渲染器
│   ├── CasePDFView.swift                # CGPDFDocument 容错光栅化官方样张查看器
│   ├── Compare.swift                    # 左右分栏同案对照阅读视图
│   ├── AI.swift                         # 多服务商通用流式 AI 客户端与钥匙串存储
│   ├── PKULawMCP.swift                  # 北大法宝 MCP 全文检索与法条即看客户端（可选）
│   └── LawTarget.swift                  # 国家法律法规数据库等外部检索链接构造
├── Web/
│   ├── reader.html                      # 阅读器画布骨架
│   ├── reader.css                       # 纸面中文排版、深浅主题与自适应边注样式
│   └── reader.js                        # 划词高亮、段落对齐边注、引注浮层与文内查找交互
└── scripts/
    ├── build.sh                         # Release 编译与 .app 签名打包脚本
    └── install.sh                       # 本地一键替换安装脚本
```

---

## 数据存储与隐私说明

- **本地数据路径**：`~/Library/Application Support/CaseReaderCN/library.sqlite`（存放本地全文索引、个人高亮批注及增量导入文书，卸载或重置时删除该目录即可）。
- **凭证安全**：所有 AI 服务商 API Key 与北大法宝 MCP Token 均通过系统 `Security` 框架保存在本机 macOS 钥匙串（Service: `app.casereader.cn`），不会写入任何明文文件，应用本身不包含任何遥测或统计代码。

---

## 开源协议与免责声明

本项目采用 [MIT License](LICENSE) 开源。应用内置及检索展示的司法案例与法规信息仅供法律实务检索、教学与学术研究参考，不构成任何正式法律意见。
