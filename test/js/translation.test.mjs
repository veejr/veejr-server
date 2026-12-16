import {test} from "node:test"
import assert from "node:assert/strict"
import {detectSource, modelPath, showTranslation} from "../../assets/js/veejr/translation.js"

const settings = {
  translationTarget: "en",
  conversationLanguages: "it,fr",
  supportedLanguages: "en,it,de,fr,es",
}

test("detects foreign prose but skips known, ambiguous and unsupported messages", () => {
  assert.equal(detectSource("Hallo wie geht es dir?", settings), "de")
  assert.equal(detectSource("Hola, ¿cómo estás?", settings), "es")
  for (const text of [
    "How are you today?", "Je suis heureux de te voir", "Buongiorno, come stai oggi?",
    "こんにちは、今日はいい天気ですね。", "1234 🚲", "Hello",
  ]) {
    assert.equal(detectSource(text, settings), null, text)
  }
  assert.equal(detectSource("Hallo wie geht es dir?", {...settings, translationTarget: ""}), null)
})

test("uses a single model for English and pivots through English for other pairs", () => {
  assert.deepEqual(modelPath("de", "en"), [{from: "de", to: "en"}])
  assert.deepEqual(modelPath("es", "de"), [{from: "es", to: "en"}, {from: "en", to: "de"}])
})

function originalMessage(t) {
  const createElement = tag => ({
    tag, children: [], hidden: false, isConnected: true, siblings: [],
    append(child) { this.children.push(child) },
    replaceChildren(...children) { this.children = children },
    after(child) { this.siblings.unshift(child) },
    addEventListener(event, handler) { this[event] = handler },
  })
  globalThis.document = {createElement}
  t.after(() => { delete globalThis.document })
  return createElement("p")
}

test("translated text is inert, preserves original link destinations and toggles back", async t => {
  const original = originalMessage(t)
  const signal = new AbortController().signal
  let input
  await showTranslation(original, "Hallo wie geht es dir? https://example.org", settings, signal,
    async texts => {
      input = texts
      return ["<b>How are you?</b>"]
    })
  assert.deepEqual(input, ["Hallo wie geht es dir?"])
  const [translated, status] = original.siblings
  assert.equal(translated.children[0], "<b>How are you?</b> ")
  assert.equal(translated.children[1].href, "https://example.org/")
  assert.equal(translated.lang, "en")
  assert.equal(original.hidden, true)
  const toggle = status.children[1]
  toggle.click()
  assert.equal(original.hidden, false)
  assert.equal(translated.hidden, true)
  toggle.click()
  assert.equal(original.hidden, true)
})

test("a failed download leaves the original visible", async t => {
  const original = originalMessage(t)
  await showTranslation(original, "Hallo wie geht es dir?", settings, new AbortController().signal,
    async () => { throw new Error("offline") })
  assert.equal(original.hidden, false)
  assert.equal(original.siblings.length, 1)
  assert.match(original.siblings[0].textContent, /unavailable/)
})

test("a translation that finishes after expiry cannot restore the text", async t => {
  const original = originalMessage(t)
  const controller = new AbortController()
  await showTranslation(original, "Hallo wie geht es dir?", settings, controller.signal,
    async () => {
      controller.abort()
      original.siblings = []
      return ["How are you?"]
    })
  assert.deepEqual(original.siblings, [])
})
