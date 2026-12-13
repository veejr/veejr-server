import {test} from "node:test"
import assert from "node:assert/strict"

import {CallSession} from "../../assets/js/veejr/call_hook.js"

function classList(...initial) {
  const classes = new Set(initial)

  return {
    add(...names) {
      names.forEach((name) => classes.add(name))
    },
    remove(...names) {
      names.forEach((name) => classes.delete(name))
    },
    contains(name) {
      return classes.has(name)
    },
  }
}

test("a microphone granted after the answering machine opens is released", async t => {
  let grant
  const devices = {getUserMedia: () => new Promise(resolve => { grant = resolve })}
  const old = Object.getOwnPropertyDescriptor(navigator, "mediaDevices")
  Object.defineProperty(navigator, "mediaDevices", {value: devices, configurable: true})
  t.after(() => {
    if (old) Object.defineProperty(navigator, "mediaDevices", old)
    else delete navigator.mediaDevices
  })
  let stopped = 0
  const hook = {}
  const ready = CallSession.acquireMedia.call(hook)
  hook.callDisposed = true
  grant({getTracks: () => [{stop: () => stopped++}, {stop: () => stopped++}]})
  assert.equal(await ready, false)
  assert.equal(stopped, 2)
  assert.equal(hook.localStream, null)
})

test("conference startup restores a previously hidden device check", () => {
  const setupEl = {classList: classList("hidden")}

  CallSession.showInitialDeviceSetup.call({setupEl, joinedCall: false})

  assert.equal(setupEl.classList.contains("hidden"), false)
  assert.equal(setupEl.classList.contains("flex"), true)
})

test("opening startup does not interrupt an already joined call", () => {
  const setupEl = {classList: classList("hidden")}

  CallSession.showInitialDeviceSetup.call({setupEl, joinedCall: true})

  assert.equal(setupEl.classList.contains("hidden"), true)
  assert.equal(setupEl.classList.contains("flex"), false)
})
