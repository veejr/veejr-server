import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
const key = JSON.parse(readFileSync(0,"utf8")).GATE_KEY
const auth = {"x-am-gate":key}
const greeting = "/api/federation/am_greeting"
// Shape only. Phoenix verifies real signatures once the upstream is running.
const signed = {...auth, "x-veejr-authority":process.env.AM_STAGE_HOST,
  "x-veejr-timestamp":String(Math.floor(Date.now()/1000)), "x-veejr-signature":"A".repeat(86)+"=="}
const tests = [
  [greeting,auth,"POST"], [greeting,signed,"GET"], [greeting,{...signed,"x-am-gate":""},"POST"],
  [greeting,{...signed,"x-veejr-authority":"unrelated.invalid"},"POST"],
  [greeting,{...signed,"x-veejr-signature":"invalid"},"POST"],
  [greeting+"?q",signed,"POST"], ["/api/federation/account_move",signed,"POST"],
  ["/api/instance",{}],["/api/instance",{"x-am-gate":"invalid"}],["/",auth],["/users/log-in",auth],
  ["/live/websocket",auth],["/api/v1/me",auth],["/api/directory/other",auth],
  ["/api/instance",{...auth,cookie:"test=true"}],["/api/instance",{...auth,authorization:"Bearer test"}],
  ["/api/instance?other",auth],["/api/federation/am_invite",auth,"POST"],["/api/federation/account_move",auth,"POST"],
]
for (const [path,headers,method] of tests) {
  const response=await fetch("http://127.0.0.1:4075"+path,{headers,method})
  assert.equal(response.status,404,path)
}
assert.equal((await fetch("http://127.0.0.1:4075/api/instance",{headers:auth})).status,502)
assert.equal((await fetch("http://127.0.0.1:4075"+greeting,{headers:signed,method:"POST"})).status,502)
console.log("PASS", tests.length, "denials and two allowed requests to the empty upstream")
