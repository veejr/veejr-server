// Pure helpers for the Links add-on: turning what someone pastes into a safe
// http(s) address, and deciding how its icon should look. No DOM here, so
// `mix js.test` can exercise all of it.

const SCHEME = /^[a-z][a-z0-9+.-]*:\/\//i
// "javascript:alert(1)", "mailto:x", "data:…" — a scheme with no "//". A digit
// after the colon is a port ("localhost:4000"), not a scheme.
const BARE_SCHEME = /^[a-z][a-z0-9+.-]*:(?!\d)/i

// The address to save for `input`, or null if it is not a web link. Bare
// hosts ("example.com/docs") are taken to mean https.
export function normalizeUrl(input) {
  let value = String(input ?? "").trim()
  if (!value || /\s/.test(value)) return null
  if (!SCHEME.test(value)) {
    if (BARE_SCHEME.test(value)) return null
    value = `https://${value}`
  }

  let url
  try { url = new URL(value) } catch { return null }
  if (url.protocol !== "https:" && url.protocol !== "http:") return null
  if (url.username || url.password) return null

  const host = url.hostname
  const plausible = host.includes(".") || host === "localhost" || host.startsWith("[")
  if (!plausible || host.startsWith(".") || host.endsWith("..")) return null
  return url.href
}

// "https://www.example.com/a" → "example.com"
export function displayHost(href) {
  try { return new URL(href).hostname.replace(/^www\./, "") } catch { return "" }
}

// The label shown under a tile: the saved name, else the host.
export function linkLabel(link) {
  return (link.title || "").trim() || displayHost(link.url)
}

function graphemes(text) {
  if (typeof Intl !== "undefined" && Intl.Segmenter) {
    return [...new Intl.Segmenter(undefined, {granularity: "grapheme"}).segment(text)].map(s => s.segment)
  }
  return [...text]
}

// At most one emoji or symbol (one grapheme cluster, so flags and skin tones
// stay whole). Letters are refused: the monogram already covers those.
export function cleanEmoji(input) {
  const first = graphemes(String(input ?? "").trim())[0] || ""
  if (!first || /^[\p{L}\p{N}]/u.test(first)) return ""
  return first
}

// The monogram for a link without an emoji or a loadable site icon.
export function monogram(link) {
  const source = linkLabel(link)
  const letter = graphemes(source).find(char => /[\p{L}\p{N}]/u.test(char))
  return (letter || "#").toLocaleUpperCase()
}

// A stable hue per site, so the same host always gets the same colour.
export function hueFor(text) {
  let hash = 0
  for (const char of String(text)) hash = (Math.imul(hash, 31) + char.codePointAt(0)) | 0
  return Math.abs(hash) % 360
}

export function tileGradient(hue) {
  return `linear-gradient(140deg, hsl(${hue} 78% 62%), hsl(${(hue + 38) % 360} 72% 46%))`
}

export function softGradient(hue) {
  return `linear-gradient(140deg, hsl(${hue} 85% 94%), hsl(${(hue + 38) % 360} 70% 86%))`
}

// Where to look for the site's own icon, best first. Only https: the content
// security policy allows https images, and an http request would leak the
// visit in the clear anyway.
export function iconCandidates(href) {
  let url
  try { url = new URL(href) } catch { return [] }
  if (url.protocol !== "https:") return []
  return [`${url.origin}/apple-touch-icon.png`, `${url.origin}/favicon.ico`]
}

// The decrypted payload as a link, or null if it is not one this version reads.
export function readPayload(payload) {
  if (payload?.kind !== "link" || payload.version !== 1) return null
  const url = normalizeUrl(payload.url)
  if (!url) return null
  return {
    url,
    title: typeof payload.title === "string" ? payload.title.slice(0, 80) : "",
    emoji: cleanEmoji(payload.emoji),
  }
}
