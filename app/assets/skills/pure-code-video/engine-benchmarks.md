# Engine Benchmarks & Technical Implementation Reference

## 1. 5 路技术方案同题实测跑分

- **测试样本**：《比特币 11 月暴跌失守 $60,000》财经新闻，统一输出 `1080p60`（`66.77 s` / `4006 帧`）
- **测试日期**：2026-11-29（原作者 `@SUOHA_AI` 实机并行实测）
- **基准环境**：Windows · `15.3 GB RAM` · `RTX 4070 8GB`

| 技术路线 | 定位标签 | 渲染耗时 | 渲染速度 / 倍率 | 成片体积 | 画面表现 | 适用建议 |
|---|---|---|---|---|---|---|
| **Python/Node 静图 + FFmpeg** | 效率之王（静图卡片 + 直剪） | **91.37 s** | **43.84 fps**（快 **4.54×**） | 54.93 MB (`1080p60`) | 多段实拍快切 + 局部 60fps 动态折线声波 | **默认首选**：不启动浏览器，平板/桌面均最快最稳 |
| **Remotion + Three.js** | 视效上限（2D 主干 + 局部 3D） | 419.26 s | 仅比纯 2D 多 **+4.56 s** | 63.63 MB (`WebGL2 3D`) | 3D 碎玻璃转场 + 立体断崖 + 粒子虹吸 | **置顶代表作首选**：仅高潮幕启用 3D |
| **Remotion 2D** | 基准路线（React 网页逐帧截图） | 414.70 s | 9.66 fps | 45.70 MB | 报刊排版与动态终端走势图细腻 | 适合复杂深度长片，抢快讯偏慢 |
| **HyperFrames** | 自动质检（HTML + GSAP 时间线） | 413.86 s | 9.68 fps | 151.18 MB | 视觉质感与 Remotion 接近 | 支持对比度校验，成片体积偏大 |
| **Motion Canvas** | 矢量科普（TS 矢量绘图） | 217.58 s | 18.41 fps（快 1.91×） | **16.89 MB** | 纯矢量曲线与拓扑动画丝滑 | 适合纯原理科普拆解 |

---

## 2. 推荐项目目录结构

```text
<project_dir>/
├── .tmp/                         # 全部中间产物（实拍/AI图、分句音频、透明卡片PNG），验片后删除
├── build_audio.py                # 1. 生成 TTS + 混音母带 + 导出 timeline.json
├── render_video.py               # 2. 静图卡片 + 局部动态图 + FFmpeg 压片
├── timeline.json                 # 唯一时间轴真源（先音频后画面）
├── <Topic>_1080p60.mp4           # 最终成片
├── qa_5x5_contact_sheet.jpg      # 5×5 全景质检图
└── README.md                     # 数据来源与交付记录
```

### `timeline.json` 最小契约结构

```json
{
  "fps": 60,
  "width": 1920,
  "height": 1080,
  "total_duration_sec": 65.4,
  "acts": [
    { "id": 1, "name": "ivory_frontpage", "start_sec": 0.0, "end_sec": 13.2 },
    { "id": 3, "name": "blood_red_alert", "start_sec": 13.2, "end_sec": 24.5 },
    { "id": 4, "name": "cliff_and_news_pip", "start_sec": 24.5, "end_sec": 52.0 },
    { "id": 5, "name": "closing_quote_slate", "start_sec": 52.0, "end_sec": 65.4 }
  ],
  "segments": [
    {
      "index": 1,
      "act": 1,
      "start_sec": 0.25,
      "end_sec": 3.8,
      "tts_text": "二零二六年十一月二十八日，市场再度剧烈震荡。",
      "subtitle": "2026年11月28日，市场再度剧烈震荡",
      "hide_subtitle": false,
      "clip": ".tmp/clips/clip_01.mp4"
    },
    {
      "index": 15,
      "act": 5,
      "start_sec": 54.0,
      "end_sec": 60.5,
      "tts_text": "当潮水退去，留在牌桌上的只有现金流与风控。",
      "subtitle": "",
      "hide_subtitle": true,
      "quote_center": "当潮水退去，留在牌桌上的只有现金流与风控",
      "clip": ".tmp/clips/night_slowmo.mp4"
    }
  ]
}
```

### 编码器自动探测顺序
1. **Android PRoot / Linux ARM64**：`libx264 -preset veryfast -crf 20 -pix_fmt yuv420p`
2. **macOS**：`h264_videotoolbox -b:v 10M -pix_fmt yuv420p`
3. **NVIDIA GPU**：`h264_nvenc -preset p4 -cq 20`

### 中文字体缺字回退（防方块字 `□`）
- **Linux / Android PRoot**：`Noto Sans CJK HK` → `Noto Sans CJK SC` → `WenQuanYi Zen Hei` → `DejaVu Sans`
- **macOS / iOS**：`PingFang HK` → `PingFang SC` → `Hiragino Sans GB` → `Arial Unicode MS`
