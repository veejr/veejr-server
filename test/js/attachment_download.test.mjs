import {test} from "node:test"
import assert from "node:assert/strict"

import {attachmentDownloadUrls, attachmentMime} from "../../assets/js/veejr/hooks/shared.js"

test("a voice clip uses audio playback even when its extension also supports video", () => {
  for (const ext of ["webm", "mp4"]) {
    const name = "voice-message." + ext
    assert.equal(attachmentMime({name, mime: "audio/" + ext}), "audio/" + ext)
    assert.equal(attachmentMime({name, mime: "video/" + ext}), "video/" + ext)
    assert.equal(attachmentMime({name}), "video/" + ext)
  }
})

test("federated attachments are relayed through a same-origin browser URL", () => {
  const urls = attachmentDownloadUrls({
    id: "encrypted-video-id",
    origin: "https://remote.example",
  })

  assert.equal(
    urls[0],
    "/blobs/encrypted-video-id?origin=https%3A%2F%2Fremote.example",
  )
  assert.equal(urls.some((url) => url.startsWith("https://remote.example")), false)
})

test("legacy local attachments retain both same-origin download routes", () => {
  assert.deepEqual(attachmentDownloadUrls({id: "local-blob"}), [
    "/api/blobs/local-blob",
    "/blobs/local-blob",
  ])
})
