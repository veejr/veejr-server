import test from "node:test"
import assert from "node:assert/strict"
import { mountMailbox } from "../../assets/js/veejr/voice-tools.js"

class Element extends EventTarget {
  children = []
  dataset = {}
  value = ""
  constructor(tag) { super(); this.tag = tag }
  append(...items) { this.children.push(...items) }
  replaceChildren(...items) { this.children = items }
  setAttribute(name, value) { this[name] = value }
  pause() { this.paused = true }
  play() { this.paused = false }
  remove() { this.removed = true }
  find(key) {
    if ([this.tag, this.className, this.textContent].includes(key)) return this
    for (const child of this.children) {
      const match = child.find(key)
      if (match) return match
    }
  }
}

function envelope(id, extra = {}) {
  const attachment = { id: id.repeat(22), origin: "https://home.example", size: 12, mime: "audio/webm",
    duration_ms: 1000, key: "key", nonce: "nonce" }
  return { kind: "message", public_id: id, sent_by_me: false, sender: { handle: "@friend" },
    created_at: "2026-07-14T12:00:00Z", ciphertext: { v: 1, kind: "message", to: ["@me"],
      voicemail: { v: 1, call_id: id.repeat(22) }, attachments: [attachment] }, ...extra }
}

function setup(t) {
  let dispose
  t.after(() => dispose?.())
  const root = new Element("div")
  const document = Object.assign(new EventTarget(), { createElement: tag => new Element(tag) })
  const window = new EventTarget()
  const data = new Map()
  const localStorage = { getItem: key => data.get(key), setItem: (key, value) => data.set(key, value) }
  for (const [k,v] of Object.entries({ document, window, localStorage })) {
    const old = Object.getOwnPropertyDescriptor(globalThis, k)
    Object.defineProperty(globalThis, k, { value: v, configurable: true })
    t.after(() => old ? Object.defineProperty(globalThis, k, old) : delete globalThis[k])
  }
  const opts = {
    me: "@me@home.example", contacts: [{ handle: "@friend", id: 8 }],
    secret: () => new Uint8Array(32), box: { openFrom: p => p, toB64: b => Buffer.from(b).toString("base64") },
    request: async () => ({ envelopes: [envelope("a")] }),
    openBlob: async () => new Blob(["test"]),
  }
  function mount() {
    dispose?.()
    dispose = mountMailbox(root, opts)
  }

  const click = name => root.find(name).dispatchEvent(new Event("click"))
  const count = () => root.find("vm-unheard").textContent
  const wait = predicate => t.waitFor(() => assert.ok(predicate()), { interval: 5, timeout: 2000 })
  return { root, data, opts, mount, click, count, wait }
}

test("unheard counts only eligible incoming mail, preserves pages and never claims a partial zero", async t => {
  const { root, data, opts, mount, click, count, wait } = setup(t)
  let first = [envelope("a"), envelope("b", { sent_by_me: true }), envelope("c", { max_displays: 1 }),
    envelope("d", { expires_at: "2001-01-01" }), envelope("e", { ciphertext: null })]
  opts.request = async (_, path) => path.includes("cursor=") ? { envelopes: [envelope("f")] } :
    { envelopes: first, next_cursor: "older" }
  mount()
  await wait(() => count().includes("1+"))
  click("Play")
  await wait(() => root.find("audio"))
  const player = root.find("audio")
  for (const state of [{ currentTime: 0 }, { currentTime: 1, seeking: true }, { seeking: false, paused: true }]) {
    Object.assign(player, state)
    player.dispatchEvent(new Event("timeupdate"))
    assert.equal(data.size, 0)
  }
  player.paused = false
  player.dispatchEvent(new Event("timeupdate"))
  assert.match(count(), /None found so far/)
  assert.equal(data.size, 1)
  click("Load older messages")
  await wait(() => count().endsWith("· 1"))
  first = [envelope("g"), ...first]
  window.dispatchEvent(new Event("online"))
  await wait(() => count().endsWith("· 2"))
  opts.archived = () => true
  window.dispatchEvent(new Event("focus"))
  await wait(() => count().endsWith("· 0"))
  assert.equal(root.find("Play"), undefined)
})

test("playback survives remount only for the same account and device", async t => {
  const { root, data, opts, mount, click, count, wait } = setup(t)
  mount()
  await wait(() => root.find("Play"))
  click("Play")
  await wait(() => root.find("audio"))
  const audio = root.find("audio")
  audio.currentTime = 0.4
  audio.dispatchEvent(new Event("timeupdate"))
  mount()
  await wait(() => count().endsWith("· 0"))
  opts.me = "@me@other.example"
  mount()
  await wait(() => count().endsWith("· 1"))
  opts.me = "@me@home.example"
  data.clear()
  mount()
  await wait(() => count().endsWith("· 1"))
  opts.secret = () => null
  window.dispatchEvent(new Event("storage"))
  assert.equal(count(), "")
  assert.equal(root.find("Play"), undefined)
})

test("callback uses the current friend once and a removed message cannot play", async t => {
  const { root, opts, mount, click, count, wait } = setup(t)
  const calls = []
  const pending = Promise.withResolvers()
  opts.call = f => { calls.push(f.id); return pending.promise }
  mount()
  await wait(() => root.find("Call back"))
  click("Call back")
  click("Call back")
  assert.deepEqual(calls, [8])
  pending.resolve()
  opts.request = async () => ({ envelopes: [] })
  click("Play")
  await wait(() => count().endsWith("· 0"))
  assert.equal(root.find("audio"), undefined)
})
