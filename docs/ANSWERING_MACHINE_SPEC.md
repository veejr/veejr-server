# Veejr answering machine

**Product and protocol specification · Draft 1 · 13 December 2026**

Applies to **veej_fable** (the Phoenix implementation of veejr-server) and **veejrcentral** (Cloudflare Workers at anybodyaround.com). All new contracts and defaults below are proposals. Nothing here indicates a deployed feature. “Must” defines a release condition for the named phase.

## 1. Product decision

When an accepted friend misses a one-to-one call, let the caller leave a private audio message without redialling, finding the contact, or opening another app. The recipient can be offline. Both home servers must communicate to confirm the outcome of a federated call. A previously confirmed offer can continue if the recipient goes offline.

**Example.** Alice calls Bob from Central. Bob's Phoenix server rings his devices for 30 seconds. Nobody answers. Alice sees “No answer from Bob” and chooses **Leave a voice message**. She hears the greeting, records after a tone, listens back and presses **Send**. Later Bob unlocks Veejr, accepts the message if required, listens, and calls Alice back. Reversing the two servers gives the same experience.

### Shipping scope

| Release | Both web clients and both servers | Release boundary |
|---|---|---|
| 1.0 | Reliable rings, settings, default greeting, audio capture, review, encrypted delivery, inline playback, call back, same-server and federated calling | Both cross-implementation directions must pass before general availability |
| 1.1 | Owner-recorded greeting, encrypted sharing with current friends, fallback and revocation | Can ship independently of the mailbox |
| 1.2 | Voicemail view under Calls, locally computed unheard indicator, search by contact and date | Requires complete paginated history tests |
| Later | Native Android creation and dedicated UI, optional video, cross-device played state | Separate design decisions. Existing native calling and ordinary playback must remain compatible |

No SIP or telephone network integration, server recording, live call interception, call screening, transcription, or recording a conversation already in progress. No new media server. The first release includes federation even if local testing finishes first.

### Recommended settings

| Control | Proposed default | Behavior |
|---|---|---|
| Answering machine | On for accepted friends when the feature launches | Off removes the offer. Ordinary messaging stays available |
| Ring duration | 30 seconds | Choose 15, 30, 45 or 60. Use 60 for disabled or legacy calls |
| Offer when I choose Busy | On | Explicit Busy only. Never infer availability from presence |
| Greeting | Standard | Localized text and bundled audio. Personal in 1.1 |
| Maximum recording | 120 seconds | Fixed for 1.0. Stop at the earlier time or byte boundary |
| Alerts and storage | Existing messaging preferences | Honor acceptance, silent delivery, quotas, expiry and deletion |

These defaults require product sign-off before rollout. Keep instance rollout switches off during development. Enabling the feature never enables a microphone, records a call, or sends a message automatically.

## 2. User experience

### Caller

1. **Ringing.** Show the intended person, familiar call controls and Cancel. Use the same invitation deadline everywhere. A reconnect never resets the clock. Do not start a fresh invitation on refresh.
2. **Offer.** On a confirmed eligible outcome, release call media and show “No answer from Bob” or “Bob is busy.” Offer **Leave a voice message**, **Write a message**, and **Close**. Preserve the original return destination. No automatic navigation away while deciding.
3. **Greeting.** The first action unlocks the identity if needed and plays “Please leave a message after the tone. You can listen before sending.” Show the words, replay, skip, and a distinct **Start recording** control. If playback is blocked, offer manual Play. Text alone must permit completion.
4. **Capture.** Only Start recording requests a new audio-only stream. Wait for permission and end greeting playback. Play a short local cue, then start the recorder. Show a simultaneous visual cue, persistent recording indicator, elapsed time, time remaining, **Stop** and **Discard**. The cue, greeting, camera, remote audio and shared screen must be absent from the capture.
5. **Review.** Stop or the limit releases the microphone immediately. Show the fixed recipient with full handle, duration, player, **Record again**, **Discard** and **Send**. Replacing a take requires confirmation if it would destroy the only copy. An empty take cannot be sent.
6. **Delivery.** After Send, distinguish “Queued on this device”, “Sending”, “Sent” and “Couldn’t send”. Sent means the sender's home accepted the batch. Show Delivered or Read only under existing receipt rules. No inference that anyone listened. Return to the direct conversation on success with a link back to the originating screen.

Maintain a separate voicemail draft keyed by signed-in account and call. Never include a normal composer's existing text, files, group recipients, schedule, reply context or disappearing-message controls. Never infer the recipient from a return URL, display name, query string or client-provided handle. When no conversation exists, resolve the friend from the original call and open a first-message composer.

### Recipient

- Keep **Accept**, **Busy**, and **Reject** distinct. In Central, expose the Busy action already understood by the channel. The original ring disappears on all devices after resolution. Answering on another device dismisses sibling rings.
- If the caller leaves without sending, there is no voicemail or voicemail push. Do not fabricate a new message for a missed ring.
- Apply standard message consent, notification visibility and quiet settings. Before acceptance or unlock, display a generic message indication only. After decryption show **Voicemail**, sender, timestamp, duration, play/pause, seek, reply and **Call back**. No autoplay. Check current friendship and calling availability on callback.
- If audio is unavailable, expired, corrupt, or unsupported, display a reason and a safe retry or existing download option where appropriate. Never treat a download or a read receipt as playback.

### Accessibility and interruptions

Use real buttons, visible focus, keyboard operation and a named dialog with focus restoration. Announce state changes and the last ten seconds once. Do not announce every timer tick. Provide visual alternatives for audio cues, reduced motion, legible contrast and touch targets of at least 44 CSS pixels. Test both narrow and desktop screens. The recording stage must reveal which microphone is active where available.

Permission denied, no microphone, unsupported recording or locked keys must leave Write and Close usable where possible. If the track ends, the device locks or the page becomes hidden during capture, stop safely and review any complete audio. Never send partial audio automatically. Offer to discard before navigation. On teardown stop every track, cancel pending callbacks and release object URLs, including streams returned after the view was destroyed. Clear unsubmitted media on sign-out. Only items explicitly queued by Send may persist encrypted.

## 3. Eligibility and call lifecycle

The caller originates the invitation. **The callee's home is the only authority for the initial ring outcome.** For local calls both roles run on one server. In a federation the caller's home keeps a mirror. Neither a client timer nor an unconfirmed mirror may offer voicemail.

| First event committed at the authority | Stored call state | Decision | Offer to original caller |
|---|---|---|---|
| Accept strictly before deadline | `accepted` | `accepted` | Never, even after media failure |
| Deadline reached, still ringing | `missed` | `timeout` | Yes when enabled |
| Explicit Busy before deadline | `declined` | `busy` | Only when enabled and Busy is allowed |
| Explicit Reject before deadline | `declined` | `declined` | Never |
| Caller cancellation or abandoned ring before deadline | `cancelled` | `cancelled` | Never |
| Unreachable home, setup failure, uncertainty | `failed` or local unresolved state | No confirmed decision | Never |
| Hangup or connection loss after acceptance | Normal end state | Preserve `accepted` | Never |

Only an originally two-person member call between current accepted friends qualifies. A started one-to-one scheduled call qualifies under the same rules. A missed calendar appointment alone does not. Exclude guest links, watch parties, game voice, group calls and third-person rings. For local calls, the first committed additional invite permanently removes eligibility for that call, even if the third person declines. Retain the existing group lifecycle. Reject any additional participant in federated calls on both servers.

### One deadline and one winner

- Persist the invitation deadline in UTC seconds on creation by the authority. Snapshot the duration for this attempt. Changes to duration apply next call. Turning off voicemail or revoking friendship suppresses future offers and greeting retrieval. A message already delivered cannot be recalled by changing this switch.
- Use authoritative server time at the guarded write. If `now >= deadline`, first settle any still-ringing initial invitation as timeout. A late Accept, Busy or Reject cannot win. A caller who pressed Cancel must never see a newly arriving prompt, even if timeout already won remotely. If Accept won, Cancel becomes an ordinary hangup.
- Persist the immutable first decision separately from the mutable call state. Update call and participants atomically. For timeout mark the invitee `missed` and the caller `left`. For Busy or Reject preserve that participant reason. For cancellation leave both. For Accept mark both joined. Only the winner emits initial side effects after commit. Replays return current state.
- Expiry must run on timer, restart recovery, join, decline, cancel, listing pending rings, reconnect, repeat start and status reads. Repeating Start reuses a genuinely active call. An expired invitation must never block a new one. Use the same public call ID for a retry of the same attempt.
- Close ringing banners, desktop notifications, Android pushes and channel watchers. Publish the correct participant and call events. End capture and peer connections before the post-call UI. No further WebRTC offers, signals or rejoin after an unanswered outcome.
- The server's committed acceptance is decisive. Phoenix currently commits when the callee opens the connected call page. Central obtains local media before posting Accept. Make Central submit the answer on explicit click before device setup, then buffer negotiation until ready. Never offer voicemail while an accepted user chooses devices. No automatic answer on the recipient's behalf.
- Target the expiry notification within two seconds of the deadline on a healthy local instance and within five seconds across healthy peers. A late timer must affect responsiveness only. It must never permit a late answer.

### Offer lifetime

Return an offer only to the authenticated original caller for a confirmed eligible decision. Permit opening it for five minutes after the decision. Recheck account, friendship, keys and effective policy when opening. Once recording starts let review finish. A later Send is an ordinary encrypted message subject to current delivery rules. Use a single draft per call on the current browser and dismiss sibling prompts when possible. The encrypted tag controls presentation. It cannot prove a missed call. A modified client can always send a permitted voice note. No server claim of one message per call.


## 4. Federation contract

### Discovery and compatible rollout

Use the existing public `GET /api/instance` for peer discovery. Add `federation_extensions.answering_machine: 1`. Independently advertise `extensions.answering_machine: 1` in `GET /api/v1/capabilities` for local clients. Version 1 covers settings, authoritative call resolution, the offer lookup and ordinary encrypted audio messages. Advertise `answering_machine_greetings: 1` separately on both discovery surfaces only when 1.1 is ready. Never advertise per-user settings publicly.

Use short-lived discovery caching (proposed maximum five minutes). Verify the expected instance authority and pinned signing identity. Do not select by version string. Start the new flow only when both servers support it and the initiating home enables it. A legacy or undiscovered peer gets the existing `call_invite` path, normal 60-second calls, and no automatic voicemail. An explicit **Write a message** can still open the ordinary recorder. Old clients may ignore the new offer and play a normal audio attachment.

Select the protocol **before** creating a remote invitation. Once a new-style invite has been transmitted, never retry it as legacy, even after an HTTP timeout or stale capability cache. Report an unconfirmed attempt, reconcile or cancel it by the same ID, and refresh discovery for the next call. This prevents a second ring.

### Proposed signed operations

All paths below are new POST operations under `/api/federation/`. Use the existing signed request implementation, verified author of the request, exact encoded bytes, TLS, authority pins, request freshness, peer blocking, request budgets and bounded responses. Never forward cookies or bearer tokens. Every retry signs a fresh timestamp with the same semantic body. Control responses are JSON with `Cache-Control: no-store`.

| Operation | Direction | Body in addition to `v: 1` and `call_id` | Success |
|---|---|---|---|
| `am_invite` | Caller home → callee home | `from: {username, authority}`, `to` local username, `issued_at` Unix seconds | Authoritative snapshot. Duplicate returns existing snapshot without another ring |
| `am_status` | Caller home → callee home | None | Settle if due, return current snapshot. Never create an invitation |
| `am_cancel` | Caller home → callee home | None | Atomically cancel a pending ring or return the existing decision |
| `am_result` | Callee home → caller home | `snapshot` object | Store decision on matching mirror, then acknowledge `{"ok":true}`. Duplicate is harmless |

For a negotiated call use `am_result` for the initial Accept, Busy, Reject or timeout. Reserve existing `call_update` for post-accept rejoin, hangup and disconnect. Preserve legacy handlers for old calls. A legacy `joined` cannot turn a negotiated ring into an accepted call. An accepted rejoin must refer to an already joined peer. Existing sealed `call_signal` remains unchanged. Hold new signaling until acceptance has reached the mirror. If an end crosses an acceptance, reconcile the first decision before processing the end. Never reopen an ended call.

Example invitation from Central to a Phoenix home, with illustrative identifiers and timestamps.

```json
{
  "v": 1,
  "call_id": "jzWf9nN6OQpp1uqT6k4WFg",
  "from": {"username": "alice", "authority": "anybodyaround.com"},
  "to": "bob",
  "issued_at": 1800000000
}
```

Example successful response from `am_invite`. Use the same response shape for status and cancel.

```json
{
  "ok": true,
  "snapshot": {
    "call_id": "jzWf9nN6OQpp1uqT6k4WFg",
    "revision": 0,
    "decision": "ringing",
    "expires_at": 1800000030,
    "decided_at": null,
    "offer_until": null
  }
}
```

Example signed callback from Phoenix to Central after timeout.

```json
{
  "v": 1,
  "call_id": "jzWf9nN6OQpp1uqT6k4WFg",
  "snapshot": {
    "call_id": "jzWf9nN6OQpp1uqT6k4WFg",
    "revision": 1,
    "decision": "timeout",
    "expires_at": 1800000030,
    "decided_at": 1800000030,
    "offer_until": 1800000330
  }
}
```

### Validation and reconciliation

1. **Bind the attempt.** Use a random 16-byte, unpadded base64url ID (22 characters). Persist caller and callee identities and home authorities, protocol and direction before outbound I/O. Verify `from.authority` equals the signer, resolve both identities, check accepted friendship, account status and key continuity. Bind each subsequent request to the stored peer and correct role. Local user IDs never cross homes. Require matching outer and nested IDs.
2. **Limit replay.** For a new invite require `issued_at` within 30 seconds of authority time in either direction. A retry of an existing matching invite returns its existing snapshot. Never restart its clock. A conflicting tuple receives 409. Retain the decision or a replay tombstone for at least 24 hours. Old first-seen invites cannot create a new call. Reject unsupported versions and malformed timestamps.
3. **Order events.** Revision 0 is ringing only. Revision 1 holds one of `accepted`, `cancelled`, `declined`, `busy` or `timeout`, an immutable deadline and decision time. `offer_until` is null except for eligible timeout or busy and cannot exceed decision time plus 300 seconds. A current policy check can revoke access without rewriting the decision. Ignore older snapshots, acknowledge identical repeats, reject conflicting terminal revisions and reconcile through status. No late signal or callback can revive media. A result can arrive before the invite response.
4. **Recover.** Persist a retryable result at the authority in the same commit as the decision. Deliver immediately, retry with bounded backoff (1, 3, 10, 30 seconds) until acknowledged. A mirror alarm requests status when the deadline arrives. Also query on a lost invite reply, reconnect, conflicting update or missed result. Compute remaining time from the authority's UTC deadline and recheck remotely if clocks disagree. Caller UI may say “Checking call status” for up to ten seconds. If still uncertain, stop local media, show “Couldn’t confirm the call ended”, permit ordinary messaging, and suppress voicemail for that abandoned attempt.
5. **Cancel safely.** Persist a local cancellation intent immediately, suppress prompts, retry cancel while unresolved and hang up if acceptance won. If cancel arrives first for an unknown call, store a short-lived cancellation tombstone scoped to the signed caller authority and ID, then reply 404. Reject a matching later invite for at least the fresh-invite window. If cancellation cannot cross a partition, the remote ring still expires. Never retry a stale invitation to restore UI.
6. **Bound failure.** Stop active polling after 60 seconds beyond the deadline, or 120 seconds after issue if no deadline was learned. Expire unresolved local mirrors as failed, suppress new prompts, and prevent them blocking redial. Preserve enough state to acknowledge late results and close any orphan acceptance. The callee's normal disconnected-peer recovery must also cover a caller who never attaches. Refuse delayed signaling on closed calls.

Use 400 for malformed operations, 401 for signature failures, 403 for wrong authority, forbidden role or lost friendship, 404 for an unknown scoped call, 409 for conflicting identity or decision, 429 with retry guidance for throttling, and 5xx for retryable service failures. Use the federation error shape `{"error":"..."}`. Retry only transient failures, within the above limits. Do not turn authentication failure, an invalid signature or a changed key into a legacy call.

### Worked example with a lost result

Suppose Central calls Phoenix at 12:00:00 UTC. Phoenix accepts the invite at 12:00:01 and sets the deadline to 12:00:31. A second phone reconnects at 12:00:26 and gets five seconds to answer. Phoenix commits timeout at 12:00:31 but the signed callback is lost. Central requests status and learns the timeout at 12:00:33. The offer still expires at 12:05:31. A duplicate callback does not reopen a dismissed prompt. If the phone had answered at 12:00:30, the same status lookup would return accepted and there would be no voicemail.

### Delivery sequence

| Step | Caller home | Callee home |
|---|---|---|
| 1 | Save attempt and POST `am_invite` | Check friend, create authoritative ring and schedule expiry |
| 2 | Save returned deadline and display Ringing | Alert current devices, allow replay only until the deadline |
| 3 | Await `am_result` or query `am_status` | Commit the first decision, clear all rings, send the result |
| 4 | Acknowledge, release call media if unanswered, recheck offer on user action | Return current eligibility. Serve an encrypted greeting only in 1.1 |
| 5 | Caller presses Send. Store ciphertext and queue ordinary `notify` | Apply existing message policy and record a pending or accepted copy |
| 6 | Serve the encrypted envelope and attachment under existing capabilities | Retrieve per consent, relay encrypted bytes and let the recipient device decrypt |

Only steps 1–4 change call federation. Steps 5–6 must work even when no call record remains. A caller in Phoenix and a recipient in Central use exactly the same operations with reversed roles.

## 5. Client and server contract

### Authenticated resources

The following new JSON resources use `/api/v1` device-session authentication on both platforms. Phoenix browser LiveViews call the same scoped context with `current_scope` and use LiveView events instead of minting an API token. Central uses these resources directly. All eligibility checks happen on the server. Use the existing v1 error envelope and no-store responses.

| Method and path | Request | Result |
|---|---|---|
| `GET /me/answering-machine` | No user ID | Effective settings and revision. New account defaults have revision 0 |
| `PUT /me/answering-machine` | Complete settings object with last revision | Compare and swap, increment revision, return effective settings. Replay of already applied identical values may return current state |
| `GET /calls/{call_id}/answering-machine` | Authenticated original caller only | Reauthorize, refresh federated policy via `am_status`, resolve the direct friend, return an offer or a neutral unavailable result |

```json
{
  "revision": 0,
  "enabled": true,
  "ring_seconds": 30,
  "offer_on_busy": true,
  "greeting": "standard"
}
```

Only the four durations in section 1 are valid. Require actual booleans. Reject unknown write fields and unsupported greetings with 422. Return 409 on stale conflicting settings, 401 without auth, 404 for other people's calls or foreign IDs. A known caller receives `{"available":false}` if ineligible or expired. Use 503 on an unresolved peer, then offer a retry. Every successful signed `am_status` response for an eligible terminal outcome also includes, next to `snapshot`, an `offer_allowed` boolean reflecting live policy, outside the immutable snapshot. Absence or false denies the offer. This field is between servers only.

```json
{
  "available": true,
  "call_id": "jzWf9nN6OQpp1uqT6k4WFg",
  "friend_id": "42",
  "reason": "timeout",
  "offer_until": 1800000330,
  "greeting": "standard"
}
```

Keep the existing `calls:v1` channel. Use the stored deadline for `ring.expires_at`, push expiry and browser ring events. Extend `ended` with an optional `answering_machine: {v: 1, offer_until: …}` hint only for eligible caller sessions. Keep existing reason strings `missed` and `busy`. The hint triggers a lookup and never authorizes recording by itself. A recovering caller can perform that lookup by call ID without rejoining the old call. The Phoenix LiveView must render the equivalent action before its current redirect. Never let unrelated call events overwrite a newer call or a draft.

### Encrypted voice message

Use the v1 envelope kind `message`, including the sender copy. Place the versioned marker **inside** the sealed payload. Keep a single audio attachment and no recipient besides the original callee and the sender's history copy. The following example is the plaintext before encryption. Cryptographic values are placeholders. The companion test uses real synthetic keys.

```json
{
  "v": 1,
  "kind": "message",
  "text": "",
  "to": ["@bob@home.example"],
  "sent_at": "2027-01-15T08:01:10.000Z",
  "voicemail": {"v": 1, "call_id": "jzWf9nN6OQpp1uqT6k4WFg"},
  "attachments": [{
    "id": "qVmrgYw7zcFw73vflx3eQw",
    "origin": "https://anybodyaround.com",
    "name": "voice-message.webm",
    "mime": "audio/webm",
    "size": 64000,
    "duration_ms": 8000,
    "key": "<standard base64 of 32 random bytes>",
    "nonce": "<standard base64 of 24 random bytes>"
  }]
}
```

- Detect the marker only after authenticated decryption, correct outer and inner kind, valid call ID, one direct addressee, and one well-formed audio descriptor. Treat malformed or unknown optional markers as normal messages. Treat invalid media as unavailable. An unrelated voice attachment must never appear in the voicemail list. Do not link or authorize anything by the embedded call ID alone.
- Use current browser support detection for Opus/WebM, MP4 audio and Ogg. Normalize MIME parameters for classification. Use one fresh secretbox key and nonce to encrypt the complete file once, then v1 `sealFor` with a fresh nonce per recipient and self. Validate secretbox authentication before decoding. Test actual cross-browser rendering separately from byte compatibility.
- Cap plaintext at the smaller of 5 MiB and the sender's active upload limit minus 16 bytes of secretbox overhead. Check during capture and again before upload. For oversize recordings preserve the review and explain the need to re-record. Bound downloads and decoder resources even when descriptors misstate size. Never execute filenames, HTML or foreign URLs from payloads.
- Resolve recipients at Send and before preparing a queued submission. Fail closed on missing keys, pending key change, changed contact or lost friendship. Require the exact intended peer plus self. Do not post a self-only message. An unavailable remote home after confirmation can use the existing durable message outbox.
- Use existing encrypted blob upload then include the returned ID in `attachment_ids`. Central uses `POST /api/v1/blobs` and `POST /api/v1/message-batches`. Phoenix browser uses `POST /blobs` and the existing LiveView or `/outbox/messages` handler. API clients use the v1 endpoints on either platform. No special voicemail upload, cleartext flag, call ID in the outer batch, or new public blob route.
- The sender's home stores the encrypted audio. Across homes, use existing signed notification, envelope retrieval and authenticated same-origin attachment relay to the sender's public encrypted blob capability. Do not send local credentials to the remote origin. If the origin is unavailable show pending or retry. This is not a permanent replica on the recipient's server.


### Retry and storage guarantees

The unit of retry is one explicit press of Send. Allocate a random submission ID and serialize sends across tabs. Seal the queue with the existing local identity protection. Save the exact serialized encrypted batch and attachment reference durably **before** the first batch POST. Reuse that batch after a lost response. Central must retain stable separate upload and batch idempotency keys, including through token refresh in the same device session. Phoenix browser must preserve `client_batch_id` and protect concurrent creation in the database. Its current browser upload can leave an orphan after a lost reply. Reuse a known blob ID, let the existing janitor reclaim unlinked uploads, and never submit two message batches for one retry.

If the account, device session or encryption identity changes after an ambiguous acknowledgement, do not blindly post with a new key. Check sender history for the same encrypted call and submitted attachment or ask the sender to reconcile. Display pending state until resolved. If secure local storage is unavailable, explain this before offering an online-only send and keep the take in memory on failure. Clear sealed queue entries after acknowledgement or explicit cancellation. Never silently discard a failed take or promise that cancelling an uncertain submission retracts it.

Voicemail follows the underlying message's acceptance, archive, removal, expiry, export and account-deletion rules. Do not copy bytes into a second mailbox. Remove unavailable items from derived views and revoke previews. Document that an already retrieved file cannot be forcibly erased from a recipient's device.

## 6. Personal greeting extension · 1.1

**Goal.** A verified friend can hear the owner's chosen greeting while the owner's devices are offline. The owner's home must be online. The standard greeting remains available without a special fetch.

1. The owner unlocks, records up to 20 seconds, previews and selects **Use greeting**. State clearly that accepted friends can hear and keep the greeting. Limit encrypted audio to 256 KiB for the first version. Re-record shorter on overflow. Default and reset require no uploaded audio.
2. Generate a fresh random greeting version, key and nonce. Store one secretbox ciphertext on the owner's home. Create a self-wrapped descriptor and one `sealFor` grant per eligible friend using current pinned keys. Bind the encrypted purpose `answering_machine_greeting`, version, both canonical handles, MIME, byte count, duration, key and nonce. Never use a group-wide shared private key. The server sees the grant recipients and revision.
3. Stage uploads under an authenticated owner session. Validate ownership and limits. Write grants in bounded pages, then atomically switch the active version after the self grant and intended eligible set are accounted for. If an intended grant is missing, show who will receive the default. Keep the prior version on failed publish. Use expected revision to prevent concurrent overwrites.
4. Proposed owner API under `/api/v1/me/answering-machine/greetings` uses `POST` to stage, `PUT /{version}/grants` for idempotent pages, `POST /{version}/activate` with expected revision, `GET /current` for the owner's encrypted copy, and `DELETE /current` to reset. Stage accepts base64 ciphertext, owner grant and version. Limit pages to 25 grants and use a bound JSON parameter in D1. No generic public download URL.
5. The caller requests `GET /api/v1/calls/{call_id}/answering-machine/greeting` through their own home. For a remote callee the caller's home signs `POST /api/federation/am_greeting` with `{v,call_id}`. The callee's home checks the stored caller authority, call outcome, offer lifetime, current settings, friendship, grant recipient and pinned key versions. The caller cannot select anyone else's grant. The browser never connects directly to an arbitrary greeting host.
6. Return only `{version, audio_b64, grant:{ciphertext,nonce}}` inside the authenticated response or the usual federation success wrapper. Enforce a 384 KiB encoded response ceiling, below the current 512 KiB Phoenix federation bound. Use no-store and skip service-worker caches. Open with the pinned owner's key. Verify purpose, version, handles, limits and audio authentication before playback. Fall back immediately on missing support, revoked credentials, damage or after two seconds. Ignore late responses. Never block recording on this step.
7. For new friends, create missing grants the next time the owner's unlocked client is available. Until then use standard. Removing a friend or changing keys invalidates the relevant grant immediately. Rotate ciphertext and reissue grants on next owner unlock after revocation. After owner-key rotation require a successful rewrap or fresh recording. Never claim revocation erases an already downloaded greeting.
8. Keep greeting objects in a separate private storage namespace with explicit ownership, quota accounting and reference liveness. Reclaim abandoned stages after 24 hours. Reset, account deletion and replacement must retire grants and queue retryable object deletion. Include the owner's encrypted assets in export and move handling. Never send a greeting as an unsolicited chat message.

### Voicemail view · 1.2

Add a Voicemail filter under Calls with Incoming and Sent, newest first. Show name, time, duration, play state, Play, Reply, Call back, and Open conversation. The view reflects messages already available to that user. Declined, pending, expired, removed or inaccessible messages never leak through this filter. Provide empty, locked, still indexing and unavailable states.

Build a local per-account index after unlock by paging existing authorized envelopes and recognizing the decrypted marker. Avoid mounting all audio players or downloading media while indexing. Cache only sealed metadata keyed by account and envelope ID. Incrementally update on acceptance, deletion, archive changes and sync. Clear on sign-out or account change. If an implementation cannot page all relevant history, ship a visibly partial count until completed, never a false zero. Mark played only after a playback event advances on that device. Label the indicator “Unheard on this device”. No played receipt to the sender.

## 7. Privacy and operating limits

| Surface | Permitted visibility | Excluded |
|---|---|---|
| Home servers | Call participants, states, deadlines, decision and offer eligibility, preferences, delivery metadata, blob sizes and times | Plain speech, message text, attachment keys, passphrases and private identity keys |
| Other home | Necessary identities, call decision and deadline, offer validity, standard delivery and greeting ciphertext if requested | Internal IDs, unrelated preferences, contact list, grant set and device credentials |
| Push, logs and metrics | Existing generic message or ring behavior, aggregate outcome, latency and error category | Voice content, greeting, descriptor, capability URL, keys, handles or call IDs in new diagnostics |
| Unlocked clients | Their authorized recordings, conversation and greeting | Other users' drafts, alternate recipients or plaintext in durable caches |

The audio tag stays encrypted, but a server can infer likely voicemail use from timing, size and an offer or greeting lookup. Do not promise anonymity. Do not put an explicit voicemail label on a server-generated push or dashboard count. Respect peer blocks, upload and message quotas, existing signed request budgets and per-account throttling on settings, replay and greeting retrieval. A sender can label a normal voice message. UI labels carry no verified evidence about the recipient's behavior.

### Reference baseline

Reviewed at Phoenix `9d99250` (0.4.47) and Central `c69301c` (0.3.0). See [Phoenix calls](https://github.com/veejr/veejr-server/blob/9d99250/lib/veejr/calls.ex), [client protocol sections 13–16 and 26](https://github.com/veejr/veejr-server/blob/9d99250/docs/CLIENT_PROTOCOL_V1.md), [Central calls](https://github.com/veejr/veejrcentral/blob/c69301c/src/calls/calls.ts), [Central web client](https://github.com/veejr/veejrcentral/blob/c69301c/web/src/calls.ts) and [Central federation handlers](https://github.com/veejr/veejrcentral/blob/c69301c/src/api/federation.ts). Repository links may require GitHub access. Production capability discovery uses [instance information](https://anybodyaround.com/api/instance) and [client capabilities](https://anybodyaround.com/api/v1/capabilities).

Read the companion implementation plan for migrations, ownership, test scenarios and release gates. The included interoperability check exercises the current cryptographic helpers only.
