---
# dsh-go:managed — delete this line to keep your own edits.
name: pptx
description: "创建、阅读、编辑与视觉质检 PowerPoint 演示文稿（.pptx）：支持 16:9 宽屏高定配色、封面/章节/KPI数据卡/双栏/表格/图文并排/封底多样版式、嵌入式本地配图（可联动 ai-image-prompt 生成）、讲者备注与 LibreOffice Kit（dsoffice）逐页渲染验片。强制遵循香港繁体与 PingFang HK 标准，开箱即用。用于「做一份 PPT」「生成演示文稿」「制作汇报幻灯片」「编辑 pptx」「/pptx」。"
---

> [!IMPORTANT]
> **交付文件語文與排版標準（最高指令）**：
> - 所有產出的正式中文簡報一律使用「香港繁體」書寫，採用香港公文慣例。
> - 字形：香港繁體正字（`為`、`說`、`溫`、`稅`、`脫`、`戶`、`裏`、`着`等）。
> - 字體：中文字體統一優先指定 `PingFang HK`（同時寫入 `a:ea`），英文/數字配合 `Arial` 或 `Calibri`；嚴禁使用 `PingFang SC`。
> - 詞彙：香港慣用（`伺服器`、`硬碟`、`記憶體`、`視像會議`、`項目`、`軟件`、`網絡`）。嚴禁使用台灣詞彙（`專案`、`軟體`、`網路`、`螢幕`）。

# PPTX Creation, Design & Visual QA (Workspace Pilot 開箱即用)

## Step 1 — Choose Your Zero-Config Approach

| 任務 | 首選零配置方案（無需安裝依賴） | 進階替代方案 |
|---|---|---|
| **新建高質感 `16:9` `.pptx` 簡報** | 直接執行內置零依賴生成器 `scripts/pptx_builder.py build spec.json deck.pptx` | 若已安裝 `pptxgenjs` 或 `python-pptx` 可直接腳本構建 |
| **自動生成簡報配圖（強制必做）** | **動筆生成 `.pptx` 前必須先調用 `generate_image`（`size: "1536x1024"`, `quality: "medium"`）生成 2–4 張無文字高清配圖存入 `assets/`** | 嚴禁使用失效外鏈佔位圖；`>=3` 頁且零配圖會被生成器直接攔截 |
| **讀取 / 檢查現有 `.pptx`** | `python3 "$SKILL_DIR/scripts/pptx_builder.py" inspect deck.pptx` | 解壓 `ppt/slides/slideN.xml` 精細編輯 |
| **逐頁視覺質檢（轉 PNG 看圖）或導 PDF** | 直接調用 Workspace Pilot 容器預裝的 `dsoffice render` / `dsoffice convert`（LibreOffice Kit WASM） | — |

```bash
SKILL_DIR="${DSH_HOME:-$HOME/.dsh}/skills/pptx"
```

---

## Step 2 — Zero-Dependency Builder Usage (`scripts/pptx_builder.py`)

純 Python 3.12 標準庫構建 `16:9` 寬屏（`13.333" × 7.5"`）標準 OOXML `.pptx`，預設主力旗艦主題為 **`illustrated_atlas`**（深青 `#173C3C` 拼版封面 + 暖象牙紙 `#FAF5E9` + 朱砂 `#A63422` 點綴 + 細底線頁腳與 Georgia 頁碼），另含 **`executive_editorial`** 與 6 套經典主題（`midnight_executive`、`ocean_gradient`、`charcoal_minimal`、`teal_trust`、`forest_moss`、`warm_terracotta`）。支援 11 種編輯級版式：`cover`（左深青 + 右滿版裁切配圖 `imagePath`）、`section`、`kpi_grid`、`two_column`、`table`、`image_split`（支援 `imageSide: "left"|"right"` + `callout`）、`dual_image_compare`、`three_column_visual`、`timeline_process`、`native_chart`（真實可編輯 OOXML `column`/`bar`/`line` 圖表）、`content` 與 `closing`。生成器強制檢查所有 `imagePath` 存在性，且 `>=3` 頁若零配圖（未顯式設置 `allowTextOnly: true`）會直接返回錯誤。

```json
{
  "theme": "illustrated_atlas",
  "deckTitle": "香港區數碼基建升級計劃",
  "cjkFont": "PingFang HK",
  "latinFont": "Arial",
  "slides": [
    {
      "layout": "cover",
      "kicker": "年度戰略匯報 · 2026",
      "title": "香港區數碼基建與人工智能升級計劃",
      "subtitle": "本地化運算架構 · 高效協作 · 零配置交付",
      "imagePath": "assets/slide_cover.png",
      "meta": "項目管理組  |  2026 年 12 月",
      "notes": "開場簡介本季度香港區核心成果與未來十二個月規劃。"
    },
    {
      "layout": "kpi_grid",
      "title": "核心營運指標一覽",
      "subtitle": "過去兩個季度關鍵效能顯著提升",
      "metrics": [
        { "value": "99.98%", "label": "核心伺服器可用率", "detail": "較上季提升 +0.07%" },
        { "value": "-38%", "label": "平均回應延遲", "detail": "由 210ms 降至 130ms" },
        { "value": "144Hz", "label": "平板工作台流暢度", "detail": "適配 3:2 寬屏協作" }
      ]
    },
    {
      "layout": "two_column",
      "title": "架構對比與升級路徑",
      "leftTitle": "現行痛點",
      "leftItems": ["多端軟件工具鏈分散", "依賴外部網絡導致延遲", "文檔與圖像工作流割裂"],
      "rightTitle": "升級方案",
      "rightItems": ["單機本地引擎閉環運行", "標準中轉站統一驅動對話與生圖", "內置 Word/Excel/PPT 零配置交付"]
    },
    {
      "layout": "image_split",
      "title": "視覺設計與工作台實景",
      "imagePath": "./slide_visual.png",
      "bullets": ["高對比度三態設計系統", "支援手寫筆批註與雙欄 Diff", "一鍵導出標準香港繁體報告"]
    },
    {
      "layout": "table",
      "title": "季度里程碑排期",
      "headers": ["階段", "核心交付物", "負責人", "狀態"],
      "rows": [
        ["第一階段", "平板工作台底座", "核心工程組", "已完成"],
        ["第二階段", "純本地雙通道引擎", "系統架構組", "已完成"],
        ["第三階段", "真機全量驗收", "質檢團隊", "進行中"]
      ]
    },
    {
      "layout": "closing",
      "title": "多謝各位",
      "subtitle": "歡迎提問與交流"
    }
  ]
}
```

構建與結構自檢：
```bash
python3 "$SKILL_DIR/scripts/pptx_builder.py" build spec.json presentation.pptx
python3 "$SKILL_DIR/scripts/pptx_builder.py" inspect presentation.pptx
```

---

## Step 3 — Presentation Design Discipline (拒絕 AI 模板感)

1. **三明治明暗對比**：封面（`cover`）、章節過渡（`section`）與封底（`closing`）採用深色主調背景，內容頁採用乾淨淺色背景，視覺節奏分明。
2. **禁止連續重複單調文字頁**：每頁必須具備明確視覺錨點（大字號 KPI 數字卡、雙欄卡片、表格或 `/ai-image-prompt` 生成的高質感配圖），相鄰兩頁切換不同版式。
3. **嚴禁 AI 廉價裝飾線**：**絕不在標題下方加彩色細線**，**絕不在卡片單側或投影片邊緣加裝飾彩條**；用留白、微底色卡片和明確字號層級（標題 32–42pt、小標 18–22pt、正文 14–16pt）拉開主次。
4. **防溢出留白**：投影片四周保留至少 `0.5"` 邊距，單頁重點控制在 3–5 條短句，絕不把大段文字硬塞進投影片導致截斷重疊。
5. **若改用 `pptxgenjs` 編寫**：顏色十六進位嚴禁帶 `#` 或 8 位透明度（否則損壞文件）；禁止共用同一個 shadow/options 物件；堆疊柱圖 `dataLabelPosition` 禁用 `outEnd`。

---

## Step 4 — Visual QA & Delivery (內置 `dsoffice`)

用 Workspace Pilot 容器預裝的 `dsoffice` 渲染逐頁圖片檢查排版（文字是否溢出、重疊、對比度不足或中文字體缺失）：

```bash
DSOFFICE="/opt/dsh/node_modules/.bin/dsoffice"
if [ -x "$DSOFFICE" ]; then
  node "$DSOFFICE" render --input presentation.pptx --output-dir ./.qa_pptx_render
  # 需要 PDF 時：
  # node "$DSOFFICE" convert --input presentation.pptx --output presentation.pdf
fi
```

核查無誤後刪除 `.qa_pptx_render`，保留成品 `.pptx` 在工作區（已授權手機存儲時同步複製至 `/sdcard/Download/Workspace Pilot/`），以 `present` 交付給用戶。
