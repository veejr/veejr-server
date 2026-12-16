// Runs only after the reader has opted in. Bergamot's worker receives text
// through postMessage. HTTP requests carry only fixed model identifiers.
import {detectAll} from "../../vendor/tinyld.js"
import {linkElement, splitLinkedText} from "./link_text.js"

export function detectSource(text, {translationTarget, conversationLanguages, supportedLanguages}) {
  const sample = text.trim().slice(0, 1000)
  if (!translationTarget || (sample.match(/\p{L}/gu)?.length || 0) < 6) return null

  const [first, second] = detectAll(sample)
  if (!first || first.accuracy < 0.1 || (second && first.accuracy < second.accuracy * 1.25)) return null

  const source = first.lang
  if (source === translationTarget || conversationLanguages.split(",").includes(source)) return null
  return supportedLanguages.split(",").includes(source) ? source : null
}

export function modelPath(from, to) {
  return from === "en" || to === "en"
    ? [{from, to}]
    : [{from, to: "en"}, {from: "en", to}]
}

// One job at a time bounds memory on long threads. Keep two most recently
// used models (enough for a pivot) and release the entire WASM heap when idle.
let worker
let nextId = 0
let pending = Promise.resolve()
let idleTimer
const loaded = new Map()
const failed = new Map()

function reset() {
  worker?.terminate()
  worker = null
  loaded.clear()
}

function call(name, args, transfer = []) {
  return new Promise((resolve, reject) => {
    const id = ++nextId
    const timeout = setTimeout(() => reject(new Error("Translation timed out")), 30000)
    worker.onmessage = ({data}) => {
      if (data.id !== id) return
      clearTimeout(timeout)
      if (data.error) reject(new Error("Translation failed"))
      else resolve(data.result)
    }
    worker.onerror = () => {
      clearTimeout(timeout)
      reject(new Error("Worker unavailable"))
    }
    worker.postMessage({id, name, args}, transfer)
  })
}

async function modelFile(pair, part) {
  const response = await fetch("/translation-models/" + pair + "/" + part + "?v=1", {
    mode: "same-origin", redirect: "error", signal: AbortSignal.timeout(90000),
  })
  if (!response.ok || response.headers.get("content-type") !== "application/octet-stream") {
    throw new Error("Model unavailable")
  }
  return response.arrayBuffer()
}

async function loadModel(model) {
  const pair = model.from + model.to
  if (loaded.has(pair)) {
    loaded.delete(pair)
    loaded.set(pair, model)
    return
  }
  if (loaded.size === 2) {
    const [oldest, unused] = loaded.entries().next().value
    await call("freeTranslationModel", [unused])
    loaded.delete(oldest)
  }
  const [weights, shortlist, vocab] = await Promise.all(
    ["model", "lex", "vocab"].map(part => modelFile(pair, part))
  )
  await call("loadTranslationModel", [model, {model: weights, shortlist, vocabs: [vocab]}],
    [weights, shortlist, vocab])
  loaded.set(pair, model)
}

export function translate(texts, from, to, signal) {
  const job = pending.then(async () => {
    if (signal.aborted) return
    const pair = from + to
    if (failed.get(pair) > Date.now()) throw new Error("Translation unavailable")
    clearTimeout(idleTimer)
    try {
      if (!worker) {
        worker = new Worker("/vendor/bergamot/translator-worker.js")
        await call("initialize", [{cacheSize: 0}])
      }
      const models = modelPath(from, to)
      for (const model of models) {
        if (signal.aborted) return
        await loadModel(model)
      }
      if (signal.aborted) return
      const result = await call("translate", [{
        models, texts: texts.map(text => ({text, html: false, qualityScores: false})),
      }])
      return result.map(item => item.target.text)
    } catch (error) {
      // Avoid retrying a failed download for every bubble in the thread.
      failed.set(pair, Date.now() + 30000)
      reset()
      throw error
    } finally {
      idleTimer = setTimeout(reset, 60000)
    }
  })
  pending = job.catch(() => {})
  return job
}

// Only the original links remain clickable. Never turn model output into
// a URL or markup, even if the input looks like HTML.
export async function showTranslation(original, text, settings, signal, run = translate) {
  if (signal.aborted || !original.isConnected) return
  const parts = splitLinkedText(text)
  const prose = parts.filter(part => part.type === "text" && /\p{L}/u.test(part.text))
  const source = detectSource(prose.map(part => part.text).join(" "), settings)
  if (!source) return

  const target = settings.translationTarget
  const status = document.createElement("div")
  status.className = "mt-1 text-xs opacity-75"
  status.textContent = "Translating on this device…"
  original.after(status)

  try {
    const results = await run(prose.map(part => part.text.trim()), source, target, signal)
    if (signal.aborted || !original.isConnected) return
    if (results.length !== prose.length || results.some(value => !value?.trim())) throw new Error()
    if (results.every((value, i) => value.trim() === prose[i].text.trim())) {
      status.remove()
      return
    }

    const translated = document.createElement("p")
    translated.className = original.className
    translated.lang = target
    translated.dir = "auto"
    let index = 0
    for (const part of parts) {
      if (part.type === "link") {
        translated.append(linkElement(part))
      } else if (part === prose[index]) {
        const result = results[index++].trim()
        translated.append(part.text.replace(/\S[\s\S]*\S|\S/u, () => result))
      } else {
        translated.append(part.text)
      }
    }

    const toggle = document.createElement("button")
    toggle.type = "button"
    toggle.className = "cursor-pointer py-1 font-medium underline underline-offset-2 transition hover:opacity-70"
    const language = new Intl.DisplayNames(["en"], {type: "language"}).of(source)
    const display = showOriginal => {
      original.hidden = !showOriginal
      translated.hidden = showOriginal
      toggle.textContent = showOriginal ? "Show translation" : "Show original"
    }
    toggle.addEventListener("click", () => display(original.hidden))
    status.replaceChildren("Translated from " + language + " · ", toggle)
    original.after(translated)
    display(false)
  } catch {
    if (!signal.aborted) status.textContent = "Translation unavailable · Showing original"
  }
}
