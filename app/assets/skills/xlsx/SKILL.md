---
# dsh-go:managed — delete this line to keep your own edits.
name: xlsx
description: "创建、阅读、编辑、计算与核验 Excel 电子表格（.xlsx/.csv）：支持多工作表、实时公式（SUM/SUMIFS/INDEX/MATCH）、财务色系规范、数字/百分比格式与 LibreOffice Kit（dsoffice）公式重算校验。强制遵循香港繁体与 PingFang HK 交付标准，开箱即用。用于「做一份 Excel」「生成 xlsx」「整理表格」「财务模型」「/xlsx」。"
---

> [!IMPORTANT]
> **交付文件語文與排版標準（最高指令）**：
> - 所有產出的正式中文表格一律使用「香港繁體」書寫，採用香港公文慣例。
> - 字形：香港繁體正字（`為`、`說`、`溫`、`稅`、`脫`、`戶`、`裏`、`着`等）。
> - 字體：中文字體統一優先指定 `PingFang HK`，嚴禁使用 `PingFang SC`。
> - 詞彙：香港慣用（`伺服器`、`硬碟`、`記憶體`、`視像會議`、`項目`、`軟件`、`網絡`）。嚴禁使用台灣詞彙（`專案`、`軟體`、`網路`、`螢幕`）。

# XLSX Creation, Formula Recalculation & Analysis (Workspace Pilot 開箱即用)

## Step 1 — Choose Your Zero-Config Approach

| 任務 | 首選零配置方案（無需安裝依賴） | 進階替代方案 |
|---|---|---|
| **新建專業 `.xlsx` 報表/財務模型** | 直接執行內置零依賴生成器 `scripts/xlsx_builder.py build spec.json out.xlsx` | 若已安裝 `openpyxl` / `pandas` 可直接腳本生成 |
| **讀取 / 檢查現有 `.xlsx`（含公式錯誤掃描）** | `python3 "$SKILL_DIR/scripts/xlsx_builder.py" inspect book.xlsx` | 複雜數據清洗時按需 `pip install -i https://pypi.tuna.tsinghua.edu.cn/simple openpyxl` |
| **強制重算所有公式（更新緩存值）** | 直接調用 Workspace Pilot 容器預裝的 `dsoffice recalculate`（LibreOffice Kit WASM） | — |
| **視覺檢查 / 導出 PDF** | `dsoffice render` / `dsoffice convert` | — |

```bash
SKILL_DIR="${DSH_HOME:-$HOME/.dsh}/skills/xlsx"
```

---

## Step 2 — Zero-Dependency Builder Usage (`scripts/xlsx_builder.py`)

純 Python 3.12 標準庫構建標準 OOXML `.xlsx`：支援多工作表、表頭樣式、實時 Excel 公式（字串以 `=` 開頭自動寫入 `<f>` 節點，絕不寫死合計數）、財務標準配色（`input` 藍字、`formula` 黑字、`link` 綠字、`assumption` 黃底）、貨幣/百分比/整數格式、自動欄寬與凍結首行。

```json
{
  "font": "PingFang HK",
  "sheets": [
    {
      "name": "季度財務匯總",
      "freezeHeader": true,
      "headers": ["項目類別", "第一季 (HKD)", "第二季 (HKD)", "半年度合計", "佔比"],
      "colWidths": [24, 16, 16, 18, 12],
      "colFormats": ["text", "currency", "currency", "currency", "percent"],
      "rows": [
        ["雲端伺服器支出", 120000, 135000, "=SUM(B2:C2)", "=D2/$D$5"],
        ["網絡與安全防護", 48000, 52000, "=SUM(B3:C3)", "=D3/$D$5"],
        ["軟件授權與維護", 32000, 35000, "=SUM(B4:C4)", "=D4/$D$5"],
        {
          "role": "total",
          "cells": ["總計", "=SUM(B2:B4)", "=SUM(C2:C4)", "=SUM(D2:D4)", "=SUM(E2:E4)"]
        }
      ],
      "notes": ["註：所有金額單位為港元（HKD），公式已預留動態聯動。"]
    }
  ]
}
```

構建、重算公式並做零錯誤校驗：
```bash
python3 "$SKILL_DIR/scripts/xlsx_builder.py" build spec.json report_raw.xlsx

DSOFFICE="/opt/dsh/node_modules/.bin/dsoffice"
if [ -x "$DSOFFICE" ]; then
  node "$DSOFFICE" recalculate --input report_raw.xlsx --output report.xlsx
  rm -f report_raw.xlsx
else
  mv report_raw.xlsx report.xlsx
fi

python3 "$SKILL_DIR/scripts/xlsx_builder.py" inspect report.xlsx
```

---

## Step 3 — Formula & Financial Modeling Standards (強制規則)

1. **永遠寫動態公式，禁止硬編碼計算結果**：寫 `=SUM(B2:B9)`，絕不把 Python 算出的靜態合計數字塞進合計格。
2. **零公式錯誤**：重算後用 `inspect` 核查 `formula_errors`，若出現任何 `#REF!`、`#DIV/0!`、`#VALUE!`、`#NAME?`、`#N/A`、`#NUM!` 必須修復重跑後才能交付。
3. **跨軟件相容函數**：
   - 首選穩定函數：`SUM`、`SUMIFS`、`AVERAGE`、`COUNTIF`、`INDEX`、`MATCH`、`IFERROR`、`SUMPRODUCT`、`ROUND`；
   - 避免使用在部分 LibreOffice 版本不支援動態溢出陣列的 `XLOOKUP`、`XMATCH`、`SORT`、`FILTER`、`UNIQUE`、`SEQUENCE`（改用 `INDEX/MATCH`）。
4. **財務模型規範**（用戶未另行指定時預設採用）：
   - 顏色區分：手動輸入藍字（`0000FF`）、公式黑字（`000000`）、跨表連結綠字（`008000`）、關鍵假設黃底（`FFF3B0`）；
   - 百分比存儲小數（`0.15` 配合 `0.0%` 顯示為 `15.0%`，切勿存成 `15`）；
   - 含空格的工作表名跨表引用必須加單引號：`='Assumptions Inputs'!$B$5`。
5. **交付**：保留已重算驗證的 `.xlsx` 在工作區（已授權手機存儲時同步複製至 `/sdcard/Download/Workspace Pilot/`），以 `present` 交付給用戶。
