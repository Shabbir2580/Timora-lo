import assert from "node:assert/strict"
import { planReorder } from "../lib/reorder.ts"
import { categorySlugFor, matchesCatalogueCategory } from "../lib/catalogue-category.ts"
import { getShippingDraft, updateShippingDraft, removeShippingDraft, matchesOrderWorkFilter } from "../lib/order-workflow.ts"
import { makeCsv } from "../lib/csv.ts"

const ids = ["123e4567-e89b-42d3-a456-426614174001", "123e4567-e89b-42d3-a456-426614174002", "123e4567-e89b-42d3-a456-426614174003", "123e4567-e89b-42d3-a456-426614174004"]
const item = (id, product_id, quantity, variant = "Default") => ({ id, product_id, product_name: "Previous name", quantity, variant })
const row = (id, stock, price, is_active = true) => ({ id, name: "Current product", slug: "product", description: null, price, compare_at_price: null, category: "Accessories", image_url: null, images: [], tags: [], stock, is_active })
const products = [row(ids[0], 4, "1299"), row(ids[1], 0, 500), row(ids[2], 5, 99, false), row(ids[3], 1000, 100)]
const items = [item("a", ids[0], 2), item("b", ids[0], 3), item("c", ids[1], 1), item("d", ids[2], 1), item("e", null, 1), item("f", ids[3], 120), item("g", ids[3], 1, "Gold"), item("h", ids[0], -1)]
const result = planReorder(items, products, [{product:{id:ids[0]},quantity:1},{product:{id:ids[3]},quantity:95}])
const first = result.find(entry=>entry.key===ids[0])
assert.equal(first.requested, 5)
assert.equal(first.available, 3)
assert.equal(first.product.price, 1299)
assert.equal(result.find(entry=>entry.key===ids[1]).available, 0)
assert.equal(result.find(entry=>entry.key===ids[2]).product, null)
assert.equal(result.find(entry=>entry.key===ids[3]).available, 4)
for (const key of ["e","g","h"]) assert.equal(result.find(entry=>entry.key===key).available,0)
assert.equal(planReorder([item("a",ids[0],1)], [row(ids[0],5,"")],[])[0].available,0)
assert.equal(planReorder([item("a",ids[0],1)], [row(ids[0],5,null)],[])[0].available,0)
assert.equal(planReorder([item("a",ids[0],1)], [row(ids[0],5,"oops")],[])[0].available,0)

let drafts = updateShippingDraft({}, "order-a", {courier:"Courier A", tracking:"TRACK-A"})
assert.deepEqual(getShippingDraft(drafts,"order-b"),{courier:"",tracking:""})
drafts=updateShippingDraft(drafts,"order-b",{tracking:"TRACK-B"})
assert.equal(getShippingDraft(drafts,"order-a").tracking,"TRACK-A")
drafts=removeShippingDraft(drafts,"order-b")
assert.equal(getShippingDraft(drafts,"order-a").tracking,"TRACK-A")
assert.equal(getShippingDraft(drafts,"order-b").tracking,"")
const order=(order_status,payment_provider,payment_status)=>({order_status,payment_provider,payment_status})
assert.equal(matchesOrderWorkFilter(order("delivered","cod","pending"),"cod_due",false),true)
assert.equal(matchesOrderWorkFilter(order("delivered","cod","paid"),"cod_due",false),false)
assert.equal(matchesOrderWorkFilter(order("delivered","razorpay","pending"),"cod_due",false),false)
assert.equal(matchesOrderWorkFilter(order("processing","cod","pending"),"packing",false),true)
assert.equal(matchesOrderWorkFilter(order("shipped","cod","pending"),"transit",false),true)
assert.equal(matchesOrderWorkFilter(order("confirmed","cod","pending"),"confirmed",false),true)
assert.equal(matchesOrderWorkFilter(order("confirmed","cod","pending"),"integrity",true),true)
assert.equal(makeCsv([["  =1", "\uFEFF=2", -3]]), '"\'  =1","\'\uFEFF=2","-3"')
console.log("Repeat-purchase, per-order shipping drafts, queue and CSV checks passed.")

assert.equal(categorySlugFor("  Attar & Ittar  "),"attar-ittar")
assert.equal(matchesCatalogueCategory("attar","Perfume"),true)
assert.equal(matchesCatalogueCategory("Perfume","Fragrance"),true)
assert.equal(matchesCatalogueCategory("Watches","Bags"),false)
assert.equal(matchesCatalogueCategory("headphones","Earbuds"),true)
assert.equal(matchesCatalogueCategory("constructor","Watches"),false)
assert.equal(matchesCatalogueCategory("All","Electronics"),true)
