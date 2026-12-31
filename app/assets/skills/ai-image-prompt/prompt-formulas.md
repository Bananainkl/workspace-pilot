# Director Prompt Formulas (`ai-image-prompt`)

## 1. Editorial & News Video Keyframes (`1536x1024`)
适合搭配 `/pure-code-video` 替代实拍素材，锁定统一焦段与胶片色温避免切镜出戏：

- **开场环境锚点（第 1 幕）**：
  `Editorial wide-angle photograph on 35mm Kodak Portra 400, financial district glass towers at dusk seen across wet asphalt reflecting warm amber streetlamps and deep slate-blue sky, restrained architectural framing with clean upper-left negative space for headline typography, subtle organic film grain, crisp natural contrast.`
- **危机/转折视觉（第 3 幕）**：
  `Dramatic low-key studio macro photograph of a dark glass trading desk, crimson LED reflections rippling across rain-speckled glass, shallow depth of field with 85mm prime lens, stark shadow contrast, restrained moody atmosphere, 35mm film scan texture.`
- **收尾沉思空镜（第 5 幕）**：
  `Quiet cinematic wide shot of a rain-streaked floor-to-ceiling office window overlooking distant blurred city lights at midnight, cool indigo ambient tone balanced by a single distant warm tungsten lamp, serene negative space centered for closing quote, organic 35mm grain.`

## 2. Executive Presentation & Document Visuals (`1536x1024` / `1024x1024`)
适合嵌入 `/pptx` 与 `/docx` 报告，保持克制、高端商务审美：

- **Apple / 极简科技硬件主图**：
  `Minimalist industrial design product photograph of an aluminum tablet resting on a warm pale travertine stone surface, soft diffused north-facing skylight casting crisp gentle shadows, clean neutral architectural backdrop with generous right-side negative space, Hasselblad medium format clarity, subtle natural surface micro-texture.`
- **概念插画（无杂乱文字）**：
  `Refined isometric editorial illustration on matte off-white paper grain, muted navy (#1E2761), ice blue (#CADCFC), and warm terracotta (#B85042) accents, clean geometric balance depicting connected modular local computing nodes, crisp vector-like edges with subtle risograph ink texture, zero embedded text.`

## 3. Portrait & Character Consistency (`1024x1024` / `1024x1536`)
- **标准肖像**：
  `Medium close-up 50mm film portrait of a 40-year-old Hong Kong architect standing beside a concrete studio window, wearing a charcoal linen jacket, natural skin pores and subtle expression lines, raked soft daylight from screen-left, neutral plaster wall background, Kodak Portra 400 color rendition.`

## 4. Aspect-Ratio & Safe-Zone Geometry
- **3:2 横幅（`1536x1024`）**：适配小米 Pad 8 Pro 屏幕与 PPT `16:9` 裁切；上下各留 `8%` 裁切余量即可无损转为 `16:9`。
- **2:3 竖幅（`1024x1536`）**：适配手机海报与短视频封面；核心主体与文字必须留在垂直中部 `65%` 安全区内，避开顶部状态栏与底部字幕区。
- **1:1 方形（`1024x1024`）**：适配文档小插图、卡片缩略图与头像；四周保留 `10%` 呼吸边距防圆角裁切。
