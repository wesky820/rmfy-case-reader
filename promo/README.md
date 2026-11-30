# 人民法院案例库阅读器 — 产品宣传片与预览动图生成工程 (`promo/`)

本目录包含 **人民法院案例库阅读器 (`rmfy-case-reader` v0.4.0)** 1080p 60fps 产品宣传片、GitHub README 预览 GIF 及海报图的确定性渲染源码，零第三方运行时代码污染。

## 目录文件说明

- `scene.html` — 自包含六幕式产品宣传片场景（`1920×1080`），暴露纯函数接口 `window.setTime(seconds)`，所有三维镜头运动、光标轨迹、逐字输入、法条浮层（`#citecard`）、段落对齐边注、全局速查（`⌥⌘K`）与多端设备展示均由时间戳 `t` 严格确定性驱动。
- `generate_audio.py` — 纯 Python 标准库（零外部依赖）立体声 `44.1 kHz` 原创配乐与交互音效合成器：温暖毛毡钢琴（Felt Piano）十小节和声进行、大提琴暖色铺底、与 `scene.html` 毫秒级对齐的机械/木质按键音、马林巴/琉璃泛音提示音、立体声音乐厅混响及 `-2.0 dBFS` 软膝限幅器。
- `render.js` — 基于离线无头 Electron（直接复用 `../windows/node_modules/electron`）的逐帧确定性渲染与 FFmpeg 编码管线（输出 `H.264 High Profile + AAC` 宣传片、双遍调色板优化的 `< 9 MB` `docs/promo-preview.gif` 与 `docs/promo-poster.png`）。

## 本地复现构建步骤

```bash
# 1. 在系统临时目录准备独立 ffmpeg 二进制（避免污染仓库目录）
mkdir -p /tmp/rmfy-promo-build
cd /tmp/rmfy-promo-build && npm init -y && npm install ffmpeg-static
cd -

# 2. 合成 36 秒 44.1kHz 立体声无损配乐与同步 UI 音效
python3 promo/generate_audio.py /tmp/rmfy-promo-build/soundtrack.wav

# 3. 预览抽检关键帧（可选，输出至 /tmp/rmfy-promo-build/check_*.png）
./windows/node_modules/.bin/electron promo/render.js --preview

# 4. 完整渲染 2,160 帧 (1920x1080 @ 60fps) 并编码 MP4 + README GIF + 海报图
./windows/node_modules/.bin/electron promo/render.js --full
```
