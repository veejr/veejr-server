import test from "node:test"
import assert from "node:assert/strict"
import nacl from "../../assets/vendor/tweetnacl.min.js"
import {openFrom, toB64} from "../../assets/js/veejr/crypto.js"
import {Diary} from "../../assets/js/veejr/hooks/diary.js"

test("diary saves only ciphertext and the owner can decrypt the date, title, and entry", async () => {
  const {publicKey, secretKey} = nacl.box.keyPair()
  const key = toB64(publicKey)
  let packet
  const hook = {
    ...Diary,
    el: {dataset: {publicKey: key}},
    editing: "entry-id",
    parts: {
      date: {value: "2026-12-03"},
      title: {value: "Thursday"},
      body: {value: "A private diary entry."},
      save: {},
      more: {},
      status: {},
    },
    secret() { return secretKey },
    resetEditor() {},
    load() {},
    pushEvent(event, payload, reply) {
      assert.equal(event, "diary_save")
      packet = payload
      reply({ok: true})
    },
  }

  await hook.save()
  assert.deepEqual(Object.keys(packet).sort(), ["ciphertext", "id", "nonce"])
  assert.equal(packet.id, "entry-id")
  assert.deepEqual(openFrom(packet.ciphertext, packet.nonce, key, secretKey), {
    kind: "diary",
    version: 1,
    date: "2026-12-03",
    title: "Thursday",
    body: "A private diary entry.",
  })
})
