// The Links add-on: a grid of pinned sites, sealed to the owner's key.
//
// Decrypted text is written with textContent, never innerHTML — see the
// security note in ../hooks.js. Addresses pass `normalizeUrl` on the way in
// and again on the way out, so only http(s) ever reaches an href.

import {getSecretKey, openFrom, sealFor} from "../crypto.js"
import {requestKeyUnlock} from "../key_unlock.js"
import {pushWithReply} from "./shared.js"
import {
  normalizeUrl,
  displayHost,
  linkLabel,
  cleanEmoji,
  monogram,
  hueFor,
  tileGradient,
  softGradient,
  iconCandidates,
  readPayload,
} from "../link_icons.js"

// Site icons already found this page visit, by origin: a src, or null for
// "none, use the monogram". Kept in memory only — a list of the sites someone
// keeps is exactly what the encryption is for.
const resolvedIcons = new Map()

function el(tag, className, text) {
  const element = document.createElement(tag)
  if (className) element.className = className
  if (text != null) element.textContent = text
  return element
}

function loadImage(src) {
  return new Promise((resolve, reject) => {
    const image = new Image()
    image.referrerPolicy = "no-referrer"
    image.decoding = "async"
    image.onload = () => image.naturalWidth >= 16 ? resolve(image) : reject(new Error("too small"))
    image.onerror = reject
    image.src = src
  })
}

async function siteIcon(href) {
  let origin
  try { origin = new URL(href).origin } catch { return null }
  if (resolvedIcons.has(origin)) return resolvedIcons.get(origin)

  const attempt = (async () => {
    for (const src of iconCandidates(href)) {
      try {
        const image = await loadImage(src)
        return {src, large: image.naturalWidth >= 96}
      } catch { /* try the next candidate */ }
    }
    return null
  })()
  resolvedIcons.set(origin, attempt)
  return attempt
}

// Draws the icon square for `link` into `box`: emoji, else monogram, then
// upgrades to the site's own icon if one loads.
export function paintIcon(box, link) {
  const hue = hueFor(displayHost(link.url) || link.url)
  const token = Symbol("icon")
  box._iconToken = token
  box.replaceChildren()
  box.style.background = link.emoji ? softGradient(hue) : tileGradient(hue)
  box.append(link.emoji
    ? el("span", "links-emoji", link.emoji)
    : el("span", "links-monogram", monogram(link)))

  if (link.emoji) return
  siteIcon(link.url).then(icon => {
    if (!icon || box._iconToken !== token) return
    const image = el("img", icon.large ? "links-img links-img-full" : "links-img")
    image.alt = ""
    image.referrerPolicy = "no-referrer"
    image.src = icon.src
    box.style.background = icon.large ? "#fff" : softGradient(hue)
    box.replaceChildren(image)
  })
}

export const Links = {
  mounted() {
    this.parts = Object.fromEntries([...this.el.querySelectorAll("[id^='links-']")].map(element => [
      element.id.slice("links-".length), element,
    ]))
    this.editing = null
    this.links = []
    this.parts.unlock.addEventListener("click", requestKeyUnlock)
    if (!this.secret()) return

    this.parts.locked.hidden = true
    this.parts.unlocked.hidden = false
    for (const field of [this.parts.url, this.parts.title, this.parts.emoji, this.parts.save]) {
      field.disabled = false
    }
    this.parts.form.addEventListener("submit", event => {
      event.preventDefault()
      event.stopPropagation()
      this.save()
    })
    this.parts.cancel.addEventListener("click", () => this.resetEditor())
    for (const field of [this.parts.url, this.parts.title, this.parts.emoji]) {
      field.addEventListener("input", () => this.schedulePreview())
    }
    this.resetEditor()
    this.load()
  },

  destroyed() {
    this.disposed = true
    clearTimeout(this.previewTimer)
    this.parts.grid.replaceChildren()
  },

  secret() {
    return getSecretKey(this.el.dataset.userId)
  },

  draft() {
    return {
      url: normalizeUrl(this.parts.url.value),
      title: this.parts.title.value.trim().slice(0, 80),
      emoji: cleanEmoji(this.parts.emoji.value),
    }
  },

  schedulePreview() {
    clearTimeout(this.previewTimer)
    this.previewTimer = setTimeout(() => this.preview(), 250)
  },

  preview() {
    const draft = this.draft()
    const {preview, "preview-icon": icon, "preview-label": label} = this.parts
    preview.dataset.state = draft.url ? "ready" : "empty"
    if (!draft.url) {
      icon.replaceChildren(el("span", "hero-link size-6 opacity-50"))
      icon.style.background = ""
      label.textContent = this.parts.url.value.trim() ? "Not a web address yet" : "Preview"
      return
    }
    paintIcon(icon, draft)
    label.textContent = linkLabel(draft)
  },

  resetEditor() {
    this.editing = null
    this.parts.url.value = ""
    this.parts.title.value = ""
    this.parts.emoji.value = ""
    this.parts.save.textContent = "Add link"
    this.parts.cancel.hidden = true
    this.parts["editor-title"].textContent = "Add a link"
    this.preview()
  },

  async load() {
    const secret = this.secret()
    if (!secret || this.loading) return
    this.loading = true
    this.parts.status.textContent = this.links.length ? "" : "Loading links…"
    try {
      const reply = await pushWithReply(this, "links_list", {})
      if (this.disposed || !this.secret()) return
      let unreadable = 0
      this.links = []
      for (const entry of reply.links) {
        let link
        try { link = readPayload(openFrom(entry.ciphertext, entry.nonce, entry.peer_key, secret)) }
        catch { link = null }
        if (link) this.links.push({id: entry.id, ...link})
        else unreadable++
      }
      this.render()
      this.parts.status.textContent = unreadable ? "Some links couldn't be decrypted with this key." : ""
    } catch (error) {
      if (!this.disposed) this.parts.status.textContent = error.message
    } finally {
      this.loading = false
    }
  },

  render() {
    this.parts.grid.replaceChildren(...this.links.map(link => this.tile(link)))
    this.parts.empty.hidden = this.links.length > 0
    this.parts.count.textContent = this.links.length
      ? `${this.links.length} link${this.links.length === 1 ? "" : "s"}`
      : ""
  },

  tile(link) {
    const item = el("li", "links-tile group")
    item.dataset.linkId = link.id
    const anchor = el("a", "links-anchor")
    anchor.href = link.url
    anchor.target = "_blank"
    anchor.rel = "noopener noreferrer"
    anchor.referrerPolicy = "no-referrer"
    anchor.title = link.url
    const box = el("span", "links-icon")
    paintIcon(box, link)
    anchor.append(box, el("span", "links-label", linkLabel(link)))

    const actions = el("div", "links-actions")
    const edit = el("button", "links-action")
    edit.type = "button"
    edit.setAttribute("aria-label", `Edit ${linkLabel(link)}`)
    edit.append(el("span", "hero-pencil-square size-3.5"))
    edit.addEventListener("click", () => this.edit(link))
    const remove = el("button", "links-action links-action-danger")
    remove.type = "button"
    remove.setAttribute("aria-label", `Remove ${linkLabel(link)}`)
    remove.append(el("span", "hero-x-mark size-3.5"))
    remove.addEventListener("click", () => this.remove(link, remove))
    actions.append(edit, remove)

    item.append(anchor, actions)
    return item
  },

  edit(link) {
    this.editing = link.id
    this.parts.url.value = link.url
    this.parts.title.value = link.title
    this.parts.emoji.value = link.emoji
    this.parts.save.textContent = "Save changes"
    this.parts.cancel.hidden = false
    this.parts["editor-title"].textContent = "Edit link"
    this.preview()
    this.parts.url.focus()
  },

  async save() {
    if (this.writing) return
    const secret = this.secret()
    if (!secret) return requestKeyUnlock()
    const draft = this.draft()
    if (!draft.url) {
      this.parts.status.textContent = "Enter a web address, like example.com."
      this.parts.url.focus()
      return
    }

    this.writing = true
    this.parts.save.disabled = true
    try {
      const payload = {kind: "link", version: 1, ...draft}
      const sealed = sealFor(this.el.dataset.publicKey, payload, secret)
      const wasEditing = this.editing
      await pushWithReply(this, "links_save", {...sealed, id: this.editing})
      if (this.disposed) return
      this.resetEditor()
      await this.load()
      if (!this.parts.status.textContent) {
        this.parts.status.textContent = wasEditing ? "Link updated." : "Link added."
      }
    } catch (error) {
      if (!this.disposed) this.parts.status.textContent = error.message
    } finally {
      this.writing = false
      this.parts.save.disabled = false
    }
  },

  async remove(link, button) {
    if (this.writing) return
    if (!this.secret() || !window.confirm(`Remove ${linkLabel(link)} from your links?`)) return
    this.writing = true
    button.disabled = true
    try {
      await pushWithReply(this, "links_delete", {id: link.id})
      if (this.disposed) return
      if (this.editing === link.id) this.resetEditor()
      await this.load()
      if (!this.parts.status.textContent) this.parts.status.textContent = "Link removed."
    } catch (error) {
      if (!this.disposed) this.parts.status.textContent = error.message
    } finally {
      this.writing = false
      button.disabled = false
    }
  },
}
