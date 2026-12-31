---
# dsh-go:managed — delete this line to keep your own edits.
name: ai-image-prompt
description: 自主撰写高质感生图提示词并直接调用已配置的 ChatGPT 图像模型生成本地 PNG 图片（支持海报、插画、UI 视觉资产、视频关键帧、PPT 配图与多比例适配）。开箱即用，自动复用 Workspace Pilot 中转站凭据。用于「帮我写提示词生图」「生成一张图片」「画一张配图」「做一张封面」「/ai-image-prompt」。
---

# AI Image Prompt & Local ChatGPT Generation (自主写提示词 + 本地生图)

## Core Principle

**绝不向用户索要占位图，绝不使用失效外链，绝不把粗糙一句话直接丢给生图模型。**
收到任何生图、配图、海报、视频关键帧或文档插图需求时：
1. **先自主扩写结构化导演级英文提示词**（六段式构图 + 真实光学质感，避免塑料“AI 感”）；
2. **立即调用本机已配置的 ChatGPT 图像模型出图落盘**（自动复用用户在 Workspace Pilot 首屏配置的标准 OpenAI 中转站与 API Key，零额外配置）；
3. **交付本地真实 PNG 文件**（优先使用 `present` 展示，并按需保存到 `/sdcard/Download/Workspace Pilot/`）。

---

## Step 1 — 6-Part Director Prompt Formula (自主写提示词法则)

按权重从高到低组织英文提示词（高权重视觉主体前置，完整模板库见 `references/prompt-formulas.md`）：

```text
[Shot Type & Lens] + [Subject & Visual Anchors] + [Pose / Single Action] + [Environment & Spatial Layout] + [Motivated Lighting & Physical Texture] + [Color Palette & Composition]
```

### 去“AI 塑料感”硬规矩
- **禁用词**：`4K`、`8K`、`UHD`、`Unreal Engine 5`、`Octane render`、`hyperrealistic`、`masterpiece`（会诱发塑料蜡像感皮肤与过度锐化）。
- **替换为真实物理光学与材质词**：`35mm Kodak Portra 400`、`editorial photography`、`natural skin pores and subtle asymmetry`、`brushed anodized aluminum`、`matte archival cotton paper`、`organic film grain`。
- **用具体定向光替代空洞形容词**：写 `raked golden-hour window sidelight`、`warm 3200K desk lamp practical key light with soft cool shadow fill`，不写 `"good lighting"`。
- **空间正向排除替代无效否定词**：写 `clean minimalist oak desk with generous negative space on the left`，不写 `"no clutter, no artifacts, no watermark"`。
- **图片内嵌中文文字规范**：仅当用户明确要求图内带字时才写入精准短文字；正式对外中文海报/封面/文档插图中的文字**一律使用香港繁體正字**，并用双引号精确拼写，控制字数简洁清晰防乱码。

---

## Step 2 — Aspect Ratio & Model Selection

| 用途场景 | 推荐尺寸 (`--size`) | 推荐模型（按优先级） |
|---|---|---|
| 横版 16:9 / 视频关键帧 / PPT 全幅配图 / 平板宽幅 | `1536x1024`（3:2 横幅，最契合小米 Pad 8 Pro 与 16:9 裁切） | `gpt-image-2.6-sunburst`（默认） / `gpt-image-2.6-flare` |
| 竖版 9:16 / 手机壁纸 / 短视频封面 / 海报 | `1024x1536` | `gpt-image-2.6-sunburst` |
| 方形图标 / 头像 / 卡片主图 | `1024x1024` | `gpt-image-2.6-sunburst` |

> 默认使用 `gpt-image-2.6-sunburst`，并在服务不可用/超时时自动回退至 `gpt-image-2.6-flare`（`quality`: 预览草图 `low`，正式交付 `medium` 或 `high`）。

---

## Step 3 — Zero-Config Execution (原生直出生图优先)

### 通道 A（默认首选，零审批、自动内嵌成图卡片）：直接调用原生 `generate_image` 工具
Workspace Pilot 已原生预挂载 `generate_image` 工具。写好六段式导演级英文提示词后，**直接调用 `generate_image`**（不要先写临时文件，也不要改用 `bash` 跑脚本，以免弹出命令审批框或落入后台轮询）：
- `prompt`：你构思好的完整导演级英文提示词；
- `aspect` / `size`：横幅海报/平板宽幅用 `1536x1024`（`3:2`），竖版海报/手机封面用 `1024x1536`（`2:3`），方形用 `1024x1024`（`1:1`）；
- `quality`：默认使用 `"medium"`（约 25 秒生成高清晰度 PNG，兼顾画质与速度；仅在用户明确要求最高精细度时再用 `"high"`）；
- `filename`：语义化英文文件名（如 `Workspace Pilot-launch-poster.png`）。

工具完成后会自动把 PNG 写入工作区并在聊天界面直接渲染为可全屏缩放、保存与分享的高清 `MediaCard` 图片卡片；回复时简明附上本次提示词要点与画面构图说明即可。

### 通道 B（批处理兜底）：仅在 `generate_image` 未挂载或视频/PPT 批量脚本内使用 Node 脚本
仅当会话工具列表中不存在 `generate_image`，或在 `pure-code-video` 批处理脚本内需要命令行落盘时，运行内置脚本：

```bash
SKILL_DIR="${DSH_HOME:-$HOME/.dsh}/skills/ai-image-prompt"
node "$SKILL_DIR/scripts/generate_image.mjs" \
  --prompt "Editorial wide shot on 35mm film..." \
  --size 1536x1024 \
  --quality medium \
  --out ./generated_hero.png
```

可选参数：
- `--model <id>`：显式指定模型（默认自动使用 `gpt-image-2.6-sunburst`，并在 404/超时/不支持时自动回退至 `gpt-image-2.6-flare`）。
- `--prompt-file <path>`：从文件读取长提示词，避免 shell 转义问题。
- `--dry-run`：仅校验中转站配置是否就绪并打印脱敏后的目标端点与模型（不发网络请求、不扣费）。

---

## Step 4 — Visual Self-Check & Delivery

1. 若当前主模型支持看图，读取刚生成的 PNG 快速核查：构图是否裁切主体、手部/文字有无畸变、光影与比例是否贴合需求；不达标则针对性微调提示词重生成 1 次。
2. 保留成品 PNG 在工作区（如同时用于 Word/PPT/视频），若用户需要相册/文件管理器直接查看且已授权手机存储，可顺手复制一份至 `/sdcard/Download/Workspace Pilot/`。
3. 回复时给出：**成图路径（并用 `present` 展示）+ 本次使用的提示词要点 + 模型与尺寸**，严禁输出任何 API Key 或凭据路径中的敏感内容。
