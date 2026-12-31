import assert from "node:assert/strict"
import { makeCsv } from "../lib/csv.ts"

assert.equal(makeCsv([["Product", "Stock"], ['Watch, "Gold"', 2]]), '"Product","Stock"\r\n"Watch, ""Gold""","2"')
for (const value of ["=1+1", "+cmd", "-cmd", "@SUM(1)", "  =1", "\tformula", "\uFEFF=1"]) {
  assert.equal(makeCsv([[value]]), '"' + "'" + value + '"')
}
assert.equal(makeCsv([[-3, "normal"]]), '"-3","normal"')
console.log("CSV formatting and formula protection checks passed.")
