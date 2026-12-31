import assert from "node:assert/strict"
import { getSafeNextPath } from "../lib/safe-next-path.ts"

for (const path of ["/", "/checkout", "/admin/orders?status=pending", "/reset-password?next=%2Faccount", "/products?q=wireless%20earbuds#results"]) {
  assert.equal(getSafeNextPath(path), path)
}

for (const path of [null, "", "https://example.com", "//example.com", "/\\example.com", "/\t/example.com", "/%5Cexample.com", "/%2Fexample.com", "/a/..//example.com", "javascript:alert(1)"]) {
  assert.equal(getSafeNextPath(path), "/", JSON.stringify(path))
}
console.log("Authentication return-path checks passed.")
