import test from "node:test"
import assert from "node:assert/strict"
import nacl from "../../assets/vendor/tweetnacl.min.js"
import {openFrom, toB64} from "../../assets/js/veejr/crypto.js"
import {
  normalizeUrl,
  displayHost,
  linkLabel,
  cleanEmoji,
  monogram,
  hueFor,
  iconCandidates,
  readPayload,
} from "../../assets/js/veejr/link_icons.js"
import {Links} from "../../assets/js/veejr/hooks/links.js"

test("normalizeUrl accepts web addresses and assumes https for bare hosts", () => {
  assert.equal(normalizeUrl("example.com"), "https://example.com/")
  assert.equal(normalizeUrl("  www.example.com/docs?q=1 "), "https://www.example.com/docs?q=1")
  assert.equal(normalizeUrl("http://example.com/a"), "http://example.com/a")
  assert.equal(normalizeUrl("localhost:4000"), "https://localhost:4000/")
})

test("normalizeUrl refuses anything that is not an http(s) site", () => {
  for (const input of [
    "", "   ", "javascript:alert(1)", "JaVaScRiPt:alert(1)", "data:text/html,hi",
    "mailto:me@example.com", "ftp://example.com", "notahost", "two words.com",
    "https://user:pass@example.com",
  ]) {
    assert.equal(normalizeUrl(input), null, input)
  }
})

test("labels, monograms, and hues", () => {
  assert.equal(displayHost("https://www.example.com/x"), "example.com")
  assert.equal(linkLabel({url: "https://www.example.com/", title: ""}), "example.com")
  assert.equal(linkLabel({url: "https://example.com/", title: " Mine "}), "Mine")
  assert.equal(monogram({url: "https://github.com/", title: ""}), "G")
  assert.equal(monogram({url: "https://example.com/", title: "  ✨ zebra"}), "Z")
  assert.equal(hueFor("example.com"), hueFor("example.com"))
  assert.ok(hueFor("example.com") >= 0 && hueFor("example.com") < 360)
})

test("cleanEmoji keeps one whole emoji and refuses letters", () => {
  assert.equal(cleanEmoji(" 🚀 "), "🚀")
  assert.equal(cleanEmoji("🇳🇱🇩🇪"), "🇳🇱")
  assert.equal(cleanEmoji("👍🏽x"), "👍🏽")
  assert.equal(cleanEmoji("abc"), "")
  assert.equal(cleanEmoji(""), "")
})

test("site icons are only looked up over https", () => {
  assert.deepEqual(iconCandidates("https://example.com/a/b"), [
    "https://example.com/apple-touch-icon.png",
    "https://example.com/favicon.ico",
  ])
  assert.deepEqual(iconCandidates("http://example.com/"), [])
})

test("readPayload drops unknown or unsafe payloads", () => {
  assert.deepEqual(readPayload({kind: "link", version: 1, url: "example.com", title: "Ex", emoji: "🚀"}),
    {url: "https://example.com/", title: "Ex", emoji: "🚀"})
  assert.equal(readPayload({kind: "link", version: 1, url: "javascript:alert(1)"}), null)
  assert.equal(readPayload({kind: "diary", version: 1, url: "example.com"}), null)
  assert.equal(readPayload(null), null)
})

test("saving a link sends only ciphertext the owner can open", async () => {
  const {publicKey, secretKey} = nacl.box.keyPair()
  const key = toB64(publicKey)
  let packet
  const hook = {
    ...Links,
    el: {dataset: {publicKey: key}},
    editing: null,
    parts: {
      url: {value: "example.com/docs"},
      title: {value: "Docs"},
      emoji: {value: "📚"},
      save: {},
      status: {},
    },
    secret() { return secretKey },
    resetEditor() {},
    load() {},
    pushEvent(event, payload, reply) {
      assert.equal(event, "links_save")
      packet = payload
      reply({ok: true})
    },
  }

  await hook.save()
  assert.deepEqual(Object.keys(packet).sort(), ["ciphertext", "id", "nonce"])
  assert.equal(packet.id, null)
  assert.deepEqual(openFrom(packet.ciphertext, packet.nonce, key, secretKey), {
    kind: "link",
    version: 1,
    url: "https://example.com/docs",
    title: "Docs",
    emoji: "📚",
  })
})

test("saving refuses a non-web address without contacting the server", async () => {
  const hook = {
    ...Links,
    el: {dataset: {}},
    parts: {url: {value: "javascript:alert(1)", focus() {}}, title: {value: ""}, emoji: {value: ""}, save: {}, status: {}},
    secret() { return new Uint8Array(32) },
    pushEvent() { assert.fail("must not push") },
  }
  await hook.save()
  assert.match(hook.parts.status.textContent, /web address/)
})
