---
# dsh-go:managed — delete this line to keep your own edits.
name: docx
description: "创建、阅读、编辑与排版专业 Word 文档（.docx）：支持公文、报告、方案、合同、备忘录、目录、页眉页脚、精美表格与插图。强制遵循香港繁体与 PingFang HK 交付标准；内置零依赖 Python 生成器与 LibreOffice Kit（dsoffice）视觉质检及导 PDF，开箱即用。用于「写一份 Word」「生成 docx」「编辑文档」「整理成报告」「/docx」。"
---

> [!IMPORTANT]
> **交付文件語文與排版標準（最高指令）**：
> - 所有產出的正式中文文件一律使用「香港繁體」書寫，採用香港公文慣例。
> - 字形：香港繁體正字（`為`、`說`、`溫`、`稅`、`脫`、`戶`、`裏`、`着`等）。
> - 字體：中文字體統一優先指定 `PingFang HK`（同時寫入 `w:eastAsia`、`w:ascii`、`w:hAnsi`），嚴禁使用 `PingFang SC`。
> - 詞彙：香港慣用（`伺服器`、`硬碟`、`記憶體`、`視像會議`、`項目`、`軟件`、`網絡`）。嚴禁使用台灣詞彙（`專案`、`軟體`、`網路`、`螢幕`）。

# DOCX Creation, Editing & Visual QA (Workspace Pilot 開箱即用)

## Step 1 — Choose Your Zero-Config Approach

| 任務 | 首選零配置方案（無需安裝依賴） | 進階替代方案 |
|---|---|---|
| **新建專業 `.docx` 報告/公文/方案** | 直接執行本技能內置零依賴生成器 `scripts/docx_builder.py build spec.json out.docx` | 若已安裝 `python-docx` 或 `docx` (npm) 亦可直接腳本生成 |
| **讀取 / 檢查現有 `.docx`** | `python3 "$SKILL_DIR/scripts/docx_builder.py" inspect doc.docx` | 解壓 `word/document.xml` 精細檢索 |
| **編輯既有 `.docx`（保留原樣式/修訂）** | 用 Python `zipfile` 解壓 → 修改 `word/document.xml`（保持 `<w:rPr>` 不變）→ 重新打包 | 如需複雜 API 編輯可按需 `pip install -i https://pypi.tuna.tsinghua.edu.cn/simple python-docx` |
| **視覺驗收（轉 PNG 看圖）或導出 PDF** | 直接調用 Workspace Pilot 容器預裝的 `dsoffice`（LibreOffice Kit WASM，無需裝 LibreOffice） | — |

```bash
SKILL_DIR="${DSH_HOME:-$HOME/.dsh}/skills/docx"
```

---

## Step 2 — Zero-Dependency Builder Usage (`scripts/docx_builder.py`)

將結構化內容寫入 `spec.json`（純 Python 3.12 標準庫，0.05 秒離線生成標準 OOXML `.docx`，預設 A4、`PingFang HK`、`w:eastAsia`、雙重 DXA 欄寬、`ShadingType.clear` 與動態頁碼）：

```json
{
  "title": "二零二六年第四季度營運匯報",
  "subtitle": "香港區業務進度與伺服器架構優化方案",
  "meta": ["日期：2026 年 12 月 8 日", "編製：項目管理組"],
  "orientation": "portrait",
  "header": "香港區營運匯報 · 機密文件",
  "footer": "第 {PAGE} 頁",
  "blocks": [
    { "type": "heading", "level": 1, "text": "一、核心結論" },
    { "type": "callout", "title": "重點摘要", "text": "本季度核心伺服器回應時間縮短 38%，系統穩定性達 99.98%。", "accent": "1E2761" },
    { "type": "paragraph", "text": "各項重點項目均按期推進，以下為主要數據對比：" },
    {
      "type": "table",
      "headers": ["指標項目", "上季度", "本季度", "變幅"],
      "colWidthsPct": [34, 22, 22, 22],
      "rows": [
        ["平均回應延遲", "210 ms", "130 ms", "-38.1%"],
        ["網絡可用率", "99.91%", "99.98%", "+0.07%"]
      ]
    },
    { "type": "list", "ordered": false, "items": ["完成核心記憶體監控升級", "落實跨地域備援硬碟演練"] },
    { "type": "image", "path": "./hero_chart.png", "widthInches": 5.8, "caption": "圖 1：季度效能走勢" },
    { "type": "page_break" }
  ]
}
```

運行構建與內容自檢：
```bash
python3 "$SKILL_DIR/scripts/docx_builder.py" build spec.json report.docx
python3 "$SKILL_DIR/scripts/docx_builder.py" inspect report.docx
```

---

## Step 3 — Formatting & OOXML Gotchas (避坑守則)

若手動使用 `docx` (npm)、`python-docx` 或直接改 XML，務必遵守以下硬規則：
- **頁面尺寸**：預設 A4（`11906 × 16838 DXA`）；橫向設 `orientation: "landscape"`。
- **表格雙重寬度**：同時設定 `w:tblGrid` 與每個儲存格的 `w:tcW`（單位 `dxa`），禁用純百分比防跨軟件錯位。
- **底紋必須用 `clear`**：表格陰影/底紋永遠使用 `w:val="clear"` + `w:fill="HEX"`，嚴禁 `solid`（會渲染為純黑塊）。
- **列表禁止手打 `•`**：必須使用 `word/numbering.xml` 編號列表（`docx_builder.py` 已自動生成）。
- **嚴禁在 run 內使用 `\n`**：每段使用獨立 `<w:p>`；分頁符必須放在獨立段落內。
- **中文字體雙寫**：務必同時設定 `w:eastAsia="PingFang HK"`，僅設 `ascii` 會在 Word/LibreOffice 中回退錯字體。
- **修訂保留**：編輯外部 `.docx` 時，先剔除 zip 內任何符號連結；僅改目標 `<w:t>` 保留原 `<w:rPr>`，不整份格式化重寫。

---

## Step 4 — Visual QA & PDF Export (內置 `dsoffice`)

當任務涉及排版美化、版面檢查或需同時交付 PDF 時，直接調用 Workspace Pilot 容器內預裝的 `dsoffice`（`/opt/dsh/node_modules/.bin/dsoffice`）：

```bash
DSOFFICE="/opt/dsh/node_modules/.bin/dsoffice"
if [ -x "$DSOFFICE" ]; then
  node "$DSOFFICE" render --input report.docx --output-dir ./.qa_docx_render --pages "1,2"
  # 需要 PDF 時：
  # node "$DSOFFICE" convert --input report.docx --output report.pdf
fi
```

1. 若模型支援看圖，檢查渲染出的 PNG 是否存在文字截斷、表格撐爆邊界或中文字體異常。
2. 驗收後刪除臨時 `.qa_docx_render` 目錄，將成品 `.docx` 留在工作區（已授權手機存儲時同步複製至 `/sdcard/Download/Workspace Pilot/`），並用 `present` 交付給用戶。
