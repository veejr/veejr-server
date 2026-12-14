import { mountVoicemail } from "../voicemail.js"
import { cacheSecretKey, getSecretKey, unlockIdentity } from "../crypto.js"
import { enqueueMessage } from "../offline_outbox.js"
import { decryptAttachmentBlob, pushWithReply } from "./shared.js"
import * as box from "../crypto.js"
import { fetchGreeting, mountGreetings, mountMailbox } from "../voice-tools.js"

function options(el) {
  const { userId, host, me, greeting } = el.dataset
  const secret = () => el.isConnected && getSecretKey(userId)
  return {
    box, host, me, greeting, secret,
    request: async (method, path, body, signal) => {
      if (!secret()) throw new Error("Unlock your keys first.")
      const res = await fetch("/voice" + path, {
        method, signal, cache: "no-store", credentials: "same-origin",
        headers: { "content-type": "application/json", "x-csrf-token": document.querySelector("meta[name=csrf-token]").content },
        body: JSON.stringify(body),
      })
      if (!res.ok) throw new Error(res.status === 409 ? "Reload to see the latest greeting." : "Request failed. Please try again.")
      return res.json()
    },
  }
}

export const VoiceLibrary = {
  mounted() {
    const { userId, enc, salt, nonce, contacts } = this.el.dataset
    const unlock = this.el.querySelector("[data-unlock]")
    const input = unlock.querySelector("input")
    const opts = options(this.el)
    const greeting = this.el.querySelector("#personal-greeting")
    const mailbox = this.el.querySelector("#voicemail-inbox")
    const render = () => {
      this.stopGreeting?.()
      this.stopMailbox?.()
      const unlocked = !!opts.secret()
      unlock.classList.toggle("hidden", unlocked)
      if (greeting) greeting.hidden = !unlocked
      if (mailbox) mailbox.hidden = !unlocked
      if (!unlocked) return
      if (greeting) this.stopGreeting = mountGreetings(greeting, opts)
      if (mailbox) this.stopMailbox = mountMailbox(mailbox, {
        ...opts, contacts: JSON.parse(contacts), openBlob: decryptAttachmentBlob,
        chat: (f, reply) => location.assign((reply ? "/messages?friend_id=" : "/messages/simple?friend=") + f.id),
        call: f => this.pushEvent("voice_call", { id: String(f.id) }),
      })
    }
    unlock.querySelector("#unlock-voice").onclick = async () => {
      const key = await unlockIdentity(input.value, enc, salt, nonce)
      input.value = ""
      if (!key) { unlock.querySelector("[role=status]").textContent = "Incorrect passphrase."; return }
      if (!this.el.isConnected) return
      cacheSecretKey(userId, key)
      render()
    }
    window.addEventListener("veejr:keys-locked", render)
    this.cleanup = () => {
      window.removeEventListener("veejr:keys-locked", render)
      this.stopGreeting?.()
      this.stopMailbox?.()
    }
    render()
  },
  destroyed() { this.cleanup?.() },
}

export const Voicemail = {
  mounted() {
    const { userId, callId, limit, greeting, enc, salt, nonce } = this.el.dataset
    const unlock = this.el.querySelector("[data-unlock]")
    const input = unlock.querySelector("input")
    let recipient
    this.cleanup = mountVoicemail(this.el.querySelector("[data-stage]"), {
      greeting, limit: Math.min(5 * 1024 * 1024, Number(limit) - 16),
      personal: this.el.dataset.personal === "true" ? signal => fetchGreeting(options(this.el), callId, recipient, signal) : undefined,
      authorize: async () => {
        if (!getSecretKey(userId)) {
          unlock.classList.remove("hidden")
          if (!input.value) {
            input.focus()
            throw new Error("Enter your encryption passphrase, then choose Leave a voice message again.")
          }
          const key = await unlockIdentity(input.value, enc, salt, nonce)
          input.value = ""
          if (!key) throw new Error("Incorrect passphrase.")
          cacheSecretKey(userId, key)
          unlock.classList.add("hidden")
        }
        recipient = await pushWithReply(this, "open_voicemail", {})
      },
      send: async take => {
        const secret = getSecretKey(userId)
        if (!secret) throw new Error("Unlock your keys before sending.")
        if (!navigator.locks || !window.indexedDB) throw new Error("Secure offline storage is unavailable.")
        const { friend_id: id, handle, public_key } = recipient
        const batchId = crypto.randomUUID()
        await enqueueMessage(userId, {
          id: batchId, kind: "message",
          selection: { friend_ids: [id], group_ids: [], include_self: false },
          recipients: [{ id, handle, public_key }],
          payload: { v: 1, kind: "message", text: "", sent_at: new Date().toISOString(), voicemail: { v: 1, call_id: callId } },
          options: {},
        }, [take], secret)
        window.dispatchEvent(new Event("veejr:flush-outbox"))
        return batchId
      },
      write: () => this.pushEvent("leave_voicemail", { write: true }),
      close: () => this.pushEvent("leave_voicemail", {}),
    })
  },
  destroyed() { this.cleanup?.() },
}
