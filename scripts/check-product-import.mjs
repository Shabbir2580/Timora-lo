import assert from "node:assert/strict"
import { parseCsv, validateProductImport, importHeaders } from "../lib/product-import.ts"
assert.deepEqual(parseCsv('a,b\r\n"x,y","z""q"\r\n'),[["a","b"],["x,y",'z"q']])
const header=importHeaders.join(",")+"\n"
const valid=validateProductImport(header+'Watch,watch,Watches,"Good, new",499,699,,sale')
assert.equal(valid.errors.length,0)
assert.equal(valid.products[0].stock,0)
assert.equal(valid.products[0].is_active,false)
assert.equal(validateProductImport(header+"Watch,watch,Watches,,0,,,").errors.length,1)
assert.equal(validateProductImport(header+"Watch,watch,Watches,,499,,javascript:alert(1),").errors.length,1)
assert.equal(validateProductImport(header+"Watch,watch,Watches,,499,,,\nWatch,watch,Watches,,499,,,").errors.length,1)
assert.throws(()=>parseCsv('"broken'))
console.log("Product import checks passed")
