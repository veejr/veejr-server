import test from "node:test"
import assert from "node:assert/strict"
import { isVoicemail, mountVoicemail } from "../../assets/js/veejr/voicemail.js"

test("only a versioned one-recipient audio message is marked as voicemail", () => {
  const item = { id: "b".repeat(22), origin: "https://home.example", size: 1000, mime: "audio/webm", duration_ms: 120000, key: "sealed", nonce: "nonce" }
  const message = { v: 1, kind: "message", to: ["@peer"], voicemail: { v: 1, call_id: "a".repeat(22) }, attachments: [item] }
  assert.equal(isVoicemail(message), true)
  for (const change of [{ voicemail: null }, { voicemail: { ...message.voicemail, v: 2 } }, { to: ["a", "b"] },
  { attachments: [item, item] }, { attachments: [{ ...item, origin: "" }] }, { attachments: [{ ...item, duration_ms: 120001 }] }, { attachments: [{ ...item, mime: "video/webm" }] }]) {
    assert.equal(isVoicemail({ ...message, ...change }), false)
  }
})

test("consent, late microphone permission, review, discard and send", async t => {
  class Element extends EventTarget {
    children = []
    constructor(tag) { super(); this.tag = tag }
    replaceChildren(...children) { this.children = children }
    append(el) { this.children.push(el) }
    querySelector(tag) { return this.children.find(n => n.tag === tag) }
    setAttribute() { }
    focus() { }
    pause() { }
    play() { return Promise.resolve() }
  }
  class Recorder {
    static isTypeSupported() { return true }
    start() { this.state = "recording" }
    stop() {
      this.state = "inactive"
      this.ondataavailable({ data: new Blob(["voice"]) })
      queueMicrotask(() => this.onstop())
    }
  }
  const doc = new EventTarget()
  doc.createElement = tag => new Element(tag)
  let requests = 0, releases = 0, sends = 0, auth = 0, now = 0, grant
  const track = { label: "test", stop: () => releases++ }
  const stream = { getTracks: () => [track], getAudioTracks: () => [track] }
  const mediaDevices = {
    getUserMedia(constraints) {
      assert.deepEqual(constraints, { audio: true, video: false })
      requests++
      return requests === 1 ? new Promise(resolve => { grant = resolve }) : Promise.resolve(stream)
    }
  }
  const window = Object.assign(new EventTarget(), { MediaRecorder: Recorder })
  let dispose
  t.after(() => dispose?.())
  for (const [k, v] of Object.entries({ window, document: doc, navigator: { mediaDevices }, Audio: Element, MediaRecorder: Recorder, performance: { now: () => now } })) {
    const old = Object.getOwnPropertyDescriptor(globalThis, k)
    Object.defineProperty(globalThis, k, { value: v, configurable: true })
    t.after(() => old ? Object.defineProperty(globalThis, k, old) : delete globalThis[k])
  }
  const root = new Element("div")
  dispose = mountVoicemail(root, {
    greeting: "local", limit: 1024, authorize: async () => { auth++ },
    send: async take => { sends++; assert.equal(take.durationMs, 1500); assert.equal(await take.file.text(), "voice"); return "entry" },
  })
  async function click(label) {
    const b = root.children[2].children.find(n => n.textContent === label)
    assert.ok(b, label)
    b.dispatchEvent(new Event("click"))
    await new Promise(resolve => setImmediate(resolve))
  }
  await click("Leave a voice message")
  assert.equal(auth, 1)
  assert.equal(requests, 0)
  await click("Start recording")
  await click("Cancel")
  grant(stream)
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(releases, 1)
  await click("Start recording")
  now += 1000
  await click("Discard")
  assert.equal(releases, 2)
  await click("Leave a voice message")
  await click("Start recording")
  now += 1500
  doc.hidden = true
  doc.dispatchEvent(new Event("visibilitychange"))
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(releases, 3)
  assert.equal(sends, 0)
  assert.ok(root.children[0].querySelector("audio"))
  await Promise.all([click("Send"), click("Send")])
  assert.equal(sends, 1)
  assert.match(root.children[0].children[0].textContent, /Queued/)
  window.dispatchEvent(new CustomEvent("veejr:outbox-sent", { detail: "entry" }))
  assert.match(root.children[0].children[0].textContent, /message sent/)
})
