import {getSecretKey, openFrom, sealFor} from "../crypto.js"
import {requestKeyUnlock} from "../key_unlock.js"
import {pushWithReply} from "./shared.js"

const buttonClass = "rounded-lg border border-base-300 px-3 py-1.5 text-sm transition hover:bg-base-200 disabled:opacity-50"

function node(tag, value, className) {
  const element = document.createElement(tag)
  element.textContent = value
  element.className = className
  return element
}

function today() {
  const date = new Date()
  const local = new Date(date.getTime() - date.getTimezoneOffset() * 60_000)
  return local.toISOString().slice(0, 10)
}

export const Diary = {
  mounted() {
    this.parts = Object.fromEntries([...this.el.querySelectorAll("[id^='diary-']")].map(element => [
      element.id.slice("diary-".length), element,
    ]))
    this.cursor = null
    this.editing = null
    this.parts.unlock.addEventListener("click", requestKeyUnlock)
    if (!this.secret()) return

    this.parts.locked.hidden = true
    this.parts.unlocked.hidden = false
    this.parts.save.addEventListener("click", () => this.save())
    this.parts.cancel.addEventListener("click", () => this.resetEditor())
    this.parts.more.addEventListener("click", () => this.load(this.cursor))
    for (const field of [this.parts.date, this.parts.title, this.parts.body, this.parts.save]) {
      field.disabled = false
    }
    this.resetEditor()
    this.load()
  },

  destroyed() {
    this.disposed = true
    this.parts.entries.replaceChildren()
    this.resetEditor()
  },

  secret() {
    return getSecretKey(this.el.dataset.userId)
  },

  resetEditor() {
    this.editing = null
    this.parts["editor-title"].textContent = "New entry"
    this.parts.date.value = today()
    this.parts.title.value = ""
    this.parts.body.value = ""
    this.parts.cancel.hidden = true
  },

  async load(cursor = null) {
    const secret = this.secret()
    if (!secret || this.loading) return

    this.loading = true
    this.parts.save.disabled = true
    this.parts.more.disabled = true
    this.parts.status.textContent = "Loading entries…"
    try {
      const page = await pushWithReply(this, "diary_page", {cursor})
      if (this.disposed || !this.secret()) return
      if (!cursor) this.parts.entries.replaceChildren()
      let unreadable = 0
      for (const entry of page.entries) {
        let payload
        try { payload = openFrom(entry.ciphertext, entry.nonce, entry.peer_key, secret) }
        catch { payload = null }
        if (payload?.kind !== "diary" || payload.version !== 1) {
          unreadable++
          continue
        }
        this.parts.entries.append(this.entryCard(entry.id, payload))
      }
      this.cursor = page.cursor
      this.parts.more.hidden = !this.cursor
      this.parts.empty.hidden = this.parts.entries.childElementCount > 0 || !!page.entries.length
      this.parts.status.textContent = unreadable ? "Some entries couldn't be decrypted with this key." : ""
    } catch (error) {
      if (!this.disposed) this.parts.status.textContent = error.message
    } finally {
      this.loading = false
      this.parts.save.disabled = this.writing || false
      this.parts.more.disabled = false
    }
  },

  entryCard(id, payload) {
    const card = node("li", "", "space-y-3 rounded-2xl border border-base-300 bg-base-100 p-4")
    const time = node("time", payload.date, "text-xs font-medium text-primary")
    time.dateTime = payload.date
    const title = node("h3", payload.title || "Untitled entry", "break-words font-semibold")
    const body = node("p", payload.body, "whitespace-pre-wrap break-words text-sm text-base-content/80")
    const controls = node("div", "", "flex gap-2")
    const edit = node("button", "Edit", buttonClass)
    const remove = node("button", "Delete", buttonClass)
    edit.type = remove.type = "button"
    edit.addEventListener("click", () => this.edit(id, payload))
    remove.addEventListener("click", () => this.remove(id, remove))
    controls.append(edit, remove)
    card.append(time, title, body, controls)
    return card
  },

  edit(id, payload) {
    this.editing = id
    this.parts["editor-title"].textContent = "Edit entry"
    this.parts.date.value = payload.date
    this.parts.title.value = payload.title
    this.parts.body.value = payload.body
    this.parts.cancel.hidden = false
    this.parts.body.focus()
  },

  async save() {
    if (this.loading || this.writing) return
    const secret = this.secret()
    if (!secret) return requestKeyUnlock()
    const date = this.parts.date.value
    const title = this.parts.title.value.trim()
    const body = this.parts.body.value.trim()
    if (!date || !body) {
      this.parts.status.textContent = "Choose a date and write an entry before saving."
      return
    }

    this.writing = true
    this.parts.save.disabled = this.parts.more.disabled = true
    try {
      const payload = {kind: "diary", version: 1, date, title, body}
      const encrypted = sealFor(this.el.dataset.publicKey, payload, secret)
      await pushWithReply(this, "diary_save", {...encrypted, id: this.editing})
      if (this.disposed) return
      this.resetEditor()
      await this.load()
      if (!this.parts.status.textContent) this.parts.status.textContent = "Entry saved."
    } catch (error) {
      if (!this.disposed) this.parts.status.textContent = error.message
    } finally {
      this.writing = false
      this.parts.save.disabled = this.parts.more.disabled = false
    }
  },

  async remove(id, button) {
    if (this.loading || this.writing) return
    if (!this.secret() || !window.confirm("Permanently delete this diary entry?")) return
    this.writing = true
    button.disabled = this.parts.save.disabled = this.parts.more.disabled = true
    try {
      await pushWithReply(this, "diary_delete", {id})
      if (this.disposed) return
      if (this.editing === id) this.resetEditor()
      await this.load()
      if (!this.parts.status.textContent) this.parts.status.textContent = "Entry deleted."
    } catch (error) {
      if (!this.disposed) this.parts.status.textContent = error.message
    } finally {
      this.writing = false
      button.disabled = this.parts.save.disabled = this.parts.more.disabled = false
    }
  },
}
