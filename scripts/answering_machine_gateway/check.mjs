import assert from "node:assert/strict"
import {readFileSync} from "node:fs"
const key = JSON.parse(readFileSync(0,"utf8")).GATE_KEY
const auth = {"x-am-gate":key}
const tests = [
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
console.log("PASS 12 blocked paths or authentication failures; only the authorized instance request reached the empty upstream")
