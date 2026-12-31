// Quote every field and neutralize spreadsheet formulas in user-controlled text.
export function makeCsv(rows: (string | number)[][]): string {
  return rows.map((row) => row.map((value) => {
    let text = String(value)
    if (typeof value === "string" && (/^[\s\uFEFF]*[=+\-@]/.test(text) || /^[\t\r\n]/.test(text))) {
      text = "'" + text
    }
    return '"' + text.replace(/"/g, '""') + '"'
  }).join(",")).join("\r\n")
}
