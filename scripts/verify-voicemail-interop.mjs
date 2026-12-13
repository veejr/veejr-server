// Usage: node --experimental-strip-types scripts/verify-voicemail-interop.mjs <Phoenix root> <Central root>
// Runs the two local client crypto modules. No user keys, calls, HTTP or database.
import assert from "node:assert/strict"
import {registerHooks} from "node:module"
import {resolve} from "node:path"
import {pathToFileURL} from "node:url"
import {randomBytes} from "node:crypto"

const [, , phoenixRoot, centralRoot] = process.argv
if (!phoenixRoot || !centralRoot) {
  throw new Error("Provide the Phoenix and Central project root paths, in that order.")
}
const url = (root, path) => pathToFileURL(resolve(root, path)).href
const central = await import(url(centralRoot, "src/crypto/veejr-crypto.ts"))
// Phoenix bundles ES modules for the browser without a package-level type.
// Keep the vendored TweetNaCl file on Node's CommonJS loader.
const esmRoot = url(phoenixRoot, "assets/js/veejr") + "/"
const hook = registerHooks({
  load(path, context, next) {
    return next(path, path.startsWith(esmRoot) ? {...context, format: "module"} : context)
  },
})
const phoenix = await import(esmRoot + "crypto.js")
const phoenixMarker = await import(esmRoot + "voicemail.js")
hook.deregister()
const centralMarker = await import(url(centralRoot, "web/src/voicemail.js"))

function syntheticAudio() {
  const b = new Uint8Array(16044)
  const d = new DataView(b.buffer)
  for (const [i,t] of [[0,"RIFF"],[8,"WAVEfmt "],[36,"data"]]) b.set(new TextEncoder().encode(t),i)
  for (const [i,n] of [[4,16036],[16,16],[24,8000],[28,8000],[40,16000]]) d.setUint32(i,n,true)
  for (const [i,n] of [[20,1],[22,1],[32,1],[34,8]]) d.setUint16(i,n,true)
  for (let i=44; i<b.length; i++) b[i]=128+Math.round(45*Math.sin((i-44)*Math.PI*880/8000))
  return b
}
const bytes = syntheticAudio()
const id = () => randomBytes(16).toString("base64url")
const a = phoenix.generateEphemeralIdentity()
const b = await central.generateIdentity(randomBytes(32).toString("hex"))
const third = phoenix.generateEphemeralIdentity()
for (const [src,dest,sender,recipient,origin,to,direction] of [
  [phoenix,central,a,b,"https://home.example","@alice@central.example","Phoenix to Central"],
  [central,phoenix,b,a,"https://central.example","@bob@home.example","Central to Phoenix"],
]) {
  const {data,key,nonce}=src.encryptBlob(bytes)
  const payload={
    v:1,kind:"message",text:"",to:[to],sent_at:new Date().toISOString(),
    voicemail:{v:1,call_id:id()},
    attachments:[{id:id(),origin,key,nonce,mime:"audio/wav",name:"voice-message.wav",size:bytes.length,duration_ms:2000}],
  }
  assert.equal(data.length,bytes.length+16)
  const box=src.sealFor(recipient.publicKey,payload,sender.secretKey)
  const copy=src.sealFor(sender.publicKey,payload,sender.secretKey)
  assert.notEqual(copy.nonce,box.nonce)
  assert.deepEqual(src.openFrom(copy.ciphertext,copy.nonce,sender.publicKey,sender.secretKey),payload)
  assert.equal(dest.openFrom(box.ciphertext,box.nonce,sender.publicKey,third.secretKey),null)
  const opened=dest.openFrom(box.ciphertext,box.nonce,sender.publicKey,recipient.secretKey)
  assert.deepEqual(opened,payload)
  assert.equal(phoenixMarker.isVoicemail(opened),true)
  assert.equal(centralMarker.isVoicemail(opened),true)
  const att=opened.attachments[0]
  assert.deepEqual(dest.decryptBlob(data,att.key,att.nonce),bytes)
  const altered=data.slice()
  altered[100]^=1
  assert.equal(dest.decryptBlob(altered,att.key,att.nonce),null)
  console.log("PASS | "+direction+" | marker, audio, sender copy, unrelated key, tamper rejection")
}
console.log("Crypto only. No real device, browser, federation transport or live account used.")
