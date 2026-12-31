---
# dsh-go:managed — delete this line to keep your own edits.
name: pure-code-video
description: 本地纯代码全自动做视频（1080p60 解说短片/财经资讯/科技快讯/科普动画）：先核实数据 → 先音频后画面锁定 timeline.json → Node sharp / Python 静图卡片 + ChatGPT 提示词配图 + FFmpeg 直剪压制 → 5×5 全景图质检交付。用于「纯代码做视频」「用代码生成视频」「做一条解说短片」「/pure-code-video」。
---

# Pure-Code Automated Video (Workspace Pilot 本机纯代码全自动做视频)

## Overview & Core Principle

面向**零预备素材**场景的纯代码全自动短视频生产流（源自 `@SUOHA_AI` 实测方案，并已深度适配 Workspace Pilot 本机 Ubuntu 24.04 PRoot 运行时，开箱即用、无需剪映/AE）：从单个选题出发，自动完成事实核查、静图/AI 配图生成、音频与时间轴锁定、代码渲染合成与 5×5 验片交付。

核心四大支柱：**两段式先核实事实 → 先音频后画面锁定唯一 `timeline.json` → 静态卡片图层 + FFmpeg 直剪压制 → 强制 5×5 全景缩略图质检**。

脚本均随本技能安装在 `$DSH_HOME/skills/pure-code-video/scripts/`，参考模板在 `references/`：
- `scripts/check_env.py`：一键探测本机 `ffmpeg`、`ffprobe`、`node`、`sharp`、`python3`、Pillow、中文字体；传 `--bootstrap` 自动补齐缺失依赖（走国内镜像，零手工配置）。
- `scripts/render_card.mjs`：直接复用 Workspace Pilot 容器预装的 Node 24 + `/opt/dsh/node_modules/sharp`（零 `npm install`），将结构化 JSON 或 SVG 渲染为 `1920×1080` 透明/不透明 PNG 图文卡片、报刊头版卡、血红警报卡、金句落版卡。
- `scripts/make_qa_sheet.py`：用 `ffprobe` 校验分辨率/帧率/音画时长，并自动拼出 `qa_5x5_contact_sheet.jpg` 供肉眼视觉验收。

---

## Step 0 — Zero-Config Environment Check (开箱即用自检)

开工前先运行一次自检（在 Android PRoot 下申请 `sandbox_permissions: "danger-full-access"`）：

```bash
SKILL_DIR="${DSH_HOME:-$HOME/.dsh}/skills/pure-code-video"
python3 "$SKILL_DIR/scripts/check_env.py"
```

- 若 `ffmpeg` 或中文字体缺失，执行一次一键补齐即可（自动使用清华源）：
  ```bash
  python3 "$SKILL_DIR/scripts/check_env.py" --bootstrap
  ```
- 若处于完全离线环境无法装 `ffmpeg`，仍可用 `scripts/render_card.mjs` 输出完整分镜 PNG 序列 + `timeline.json` + HTML5 Canvas/WebM 离线预览页，并明确告知用户当前缺少 `ffmpeg` 二进制。

---

## Engine Selection Quick Reference

同题实测（`66.77s / 4006 帧 @ 1080p60`）5 路方案对比见 `references/engine-benchmarks.md`：

| 技术路线 | 定位 | 适用场景 | 平板 PRoot 建议 |
|---|---|---|---|
| **Node sharp / Python 静图图层 + FFmpeg** | **默认首选**（快 4.54×，不启浏览器） | 日常 60s 资讯、财经/科技解说、图文快切 | **Xiaomi Pad 8 Pro 首选**，内存占用最低、出片最稳 |
| **ChatGPT 提示词关键帧 + FFmpeg Ken Burns 运镜** | 零实拍素材电影质感 | 缺公开实拍素材时，调用 `/ai-image-prompt` 生成 16:9 高质感关键帧再用 `zoompan` 推进 | 直接复用已配好的标准 OpenAI 中转站生图 |
| **Remotion + Three.js** | 旗舰代表作局部 3D | 仅第 3~4 幕高潮段需要 3D 碎玻璃/立体断崖时按需引入 | 需额外安装无头浏览器，日常不默认启用 |

---

## Four-Step End-to-End Pipeline

### Step 1 — Topic & Verified Facts (事实核查 + 素材准备)
1. **核实数据**：落实 **3~5 个精确数字与日期**，严禁编造数据；突发热点优先展示核实清单给用户确认后再压片。
2. **素材双通道（任选或混用）**：
   - **公开实拍素材**：搜集无水印 `1080p` 片段（如有英文新闻原声切片，裁掉/遮盖底部电视台滚动条 ticker，**严禁遮挡人脸**）；
   - **自主写提示词生图（推荐纯本地闭环）**：加载 `ai-image-prompt` 技能，为每一幕自主撰写电影级英文摄影提示词，调用本机已配好的 ChatGPT 生图模型（`gpt-image-2.5-sunburst` 等）生成 `1536×1024` / `16:9` 关键帧，再通过 FFmpeg 缓慢推拉（Ken Burns）制造动态运镜。

### Step 2 — Audio-First & Single Timeline Lock (`timeline.json`)
1. **口播脚本规范化**：改写为 **12~16 句**、每句 **6~15 字**的自然短气口口播；**TTS 输入文本中的所有数字与符号（`$`、小数点、百分比、年份）全部转为中文读音**防误读，同时保留画面字幕与数据卡中的数字符号。
2. **生成旁白与混音**：优先使用本机可用 TTS（如 `edge-tts`、中转站 `/v1/audio/speech` 或本地合成音轨）生成清晰旁白，并与背景节奏音/转场音效混流做响度标准化（`-14 LUFS`）。
3. **锁定唯一时间轴**：先导出唯一真源 `timeline.json`（格式见 `references/engine-benchmarks.md`），锁死每一幕、每段镜头与每句字幕的起止秒数，再开始渲染任何画面。

### Step 3 — Five-Act Visuals & Fast Render (先扬后抑五幕 + 极速合成)
1. **项目目录卫生**：在工作区为当前视频新建专属子目录（如 `/root/workspace/video_<topic>/`）；所有临时文件统一放在 `<project>/.tmp`，质检通过后清空。
2. **先扬后抑五幕结构**（利好/科普题材可按 `references/prompt-templates.md` 切换为深空蓝/霓虹金突破风）：
   - **第 1~2 幕**：暖象牙白报刊头版风 + 核心对比卡 + 实拍/AI 关键帧画中画；
   - **第 3 幕**：转场切入纯黑血红警报 + 关键数据节点卡；
   - **第 4 幕**：节奏快切 + 声波/双语卡 + 60fps 动态折线/走势屏；
   - **第 5 幕**：慢镜夜景 + 居中金句收尾（**此时必须隐藏底部字幕**）+ 极简黑幕落版。
3. **极速渲染铁律**：
   - 使用 `scripts/render_card.mjs` 一次性批量渲染静态图文 PNG 图层（不逐帧重绘静态背景，不启动浏览器截帧）；
   - 配置完整中文字体回退链（`Noto Sans CJK SC` / `Noto Sans CJK HK` / `WenQuanYi Zen Hei` / `PingFang HK`）防方块字 `□`；
   - 自动探测编码器（Android PRoot 优先 `libx264 -preset veryfast -crf 20 -pix_fmt yuv420p`；桌面端可探测 `h264_videotoolbox` / `h264_nvenc`），压制 `1920×1080`（默认 `60fps`，或按平板速度需求可选 `30fps`）。

```bash
# 示例：用内置 sharp 零依赖渲染报刊头版卡片 PNG
node "$SKILL_DIR/scripts/render_card.mjs" \
  --spec card_act1.json \
  --out .tmp/cards/act1.png
```

### Step 4 — Mandatory QA Gate & Delivery
1. **规格与 5×5 全景图质检**：
   ```bash
   python3 "$SKILL_DIR/scripts/make_qa_sheet.py" \
     --video output_1080p60.mp4 \
     --out qa_5x5_contact_sheet.jpg
   ```
2. **亲自看图确认**：检查 `qa_5x5_contact_sheet.jpg` 确认无黑帧、无方块字 `□`、无字幕遮挡或压线、第 5 幕居中金句处无底部字幕冲突。
3. **清理与交付**：清空 `.tmp`，将最终 `.mp4`、`timeline.json`、`qa_5x5_contact_sheet.jpg` 留在工作区，并在已授存储权限时复制成品 MP4 到 `/sdcard/Download/Workspace Pilot/`，用 `present` 或完整路径交付给用户。

## References
- 5 路渲染引擎跑分、`timeline.json` 契约与质检命令：`references/engine-benchmarks.md`
- 两段式万能提示词模板与三大魔改点：`references/prompt-templates.md`
