// Isolated test container only. The tunnel sees this loopback port, never
// the Phoenix browser, login, storage directories or session cookies.
import { createServer } from "node:http"
import { createHash, timingSafeEqual } from "node:crypto"
import assert from "node:assert/strict"

const peer = process.env.AM_STAGE_HOST
const expected = process.env.AM_GATE_HASH
assert.match(peer, /^veejr-am-stage-[a-f0-9]{8}\.[a-z0-9-]+\.workers\.dev$/)
assert.match(expected, /^[0-9a-f]{64}$/)
const reads = /^\/api\/(instance|directory\/phoenixuser|(?:envelopes|blobs)\/[a-zA-Z0-9_-]{16,100})$/
const writes = /^\/api\/federation\/(am_invite|am_result|am_cancel|am_status|am_greeting|presence|notify|read_receipt|call_update|call_signal)$/

function permitted(method, path, headers) {
  const credential = headers["x-am-gate"]
  if (typeof credential !== "string" || !timingSafeEqual(
    createHash("sha256").update(credential).digest(), Buffer.from(expected,"hex"))) return false
  if (headers.cookie || headers.authorization || headers.upgrade) return false
  if (method === "GET") return reads.test(path)
  return method === "POST" && writes.test(path) && headers["x-veejr-authority"] === peer &&
    /^\d{10}$/.test(headers["x-veejr-timestamp"]) && /^[a-zA-Z0-9+/]{86}==$/.test(headers["x-veejr-signature"])
}

const server = createServer(async (req, res) => {
  const deny = () => { res.writeHead(404, {"cache-control":"private, no-store"}); res.end() }
  if (!permitted(req.method, req.url, req.headers)) return deny()
  try {
    const headers = {accept:"application/json"}
    let body
    if (req.method === "POST") {
      const chunks = []
      let size = 0
      for await (const data of req) {
        size += data.length
        if (size > 524288) return deny()
        chunks.push(data)
      }
      body = Buffer.concat(chunks)
      headers["content-type"] = "application/json"
      for (const key of ["x-veejr-authority","x-veejr-signature","x-veejr-timestamp"]) headers[key] = req.headers[key]
    }
    const result = await fetch("http://127.0.0.1:4074" + req.url, {
      method:req.method, headers, body, redirect:"error", signal:AbortSignal.timeout(8000),
    })
    const type = result.headers.get("content-type") ?? ""
    const operation = req.url.split("/")[2] === "federation" ? req.url.split("/")[3] : req.url.split("/")[2]
    console.log("Federation", operation, result.status)
    if (!result.ok) { res.writeHead(result.status, {"cache-control":"no-store"}); return res.end() }
    if (!/^(application\/json|application\/octet-stream)\b/.test(type)) return deny()
    const bytes = Buffer.from(await result.arrayBuffer())
    res.writeHead(result.status, {"cache-control":"private, no-store","content-type":type})
    res.end(bytes)
  } catch {
    res.writeHead(502)
    res.end()
  }
})
server.listen(4075, "127.0.0.1", () => console.log("Federation gate on private loopback 4075"))
setTimeout(() => process.exit(0), 120 * 60 * 1000)
