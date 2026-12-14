import { mountVoicemail } from "../voicemail.js"
import { cacheSecretKey, getSecretKey, unlockIdentity } from "../crypto.js"
import { enqueueMessage } from "../offline_outbox.js"
import { pushWithReply } from "./shared.js"

export const Voicemail = {
  mounted() {
    const { userId, callId, limit, greeting, enc, salt, nonce } = this.el.dataset
    const unlock = this.el.querySelector("[data-unlock]")
    const input = unlock.querySelector("input")
    let recipient
    this.cleanup = mountVoicemail(this.el.querySelector("[data-stage]"), {
      greeting, limit: Math.min(5 * 1024 * 1024, Number(limit) - 16),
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
