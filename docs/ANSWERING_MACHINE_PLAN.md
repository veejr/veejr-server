# Implementation plan

**Veejr answering machine · Delivery plan for Draft 1 · 13 December 2026**

Start with one shared protocol and two independently deployable implementations. Work in a development checkout of Phoenix and a feature branch of Central. Keep both live instances and production credentials out of development and testing. This plan records the original baseline. The [1.0 verification record](ANSWERING_MACHINE_VERIFICATION.md) tracks the implementation, staging results and open release checks.

For the 14 December progress review, see [phase completion and next steps](ANSWERING_MACHINE_PROGRESS.md). It maps the three product phases to the actual release order, including configurable delay and federation in 1.0.

## 1. Baseline and engineering choices

| Area | Phoenix · veej_fable | Cloudflare · veejrcentral |
|---|---|---|
| Baseline | veejr-server `9d99250`, Phoenix LiveView, SQLite | `c69301c`, Hono Worker, D1, Durable Objects, Preact |
| Ring | `lib/veejr/calls.ex` uses 60 seconds. `lib/veejr/janitor.ex` defaults to hourly cleanup. Browser removes the banner after 60 seconds | `src/calls/calls.ts` and `src/realtime/hub.ts` use a 60-second CallTimer alarm. `src/maintenance.ts` has a separate 120-second fallback cutoff |
| Terminal handling | `CallLive` redirects on end, including missed and busy. The sweep updates calls alone | `web/src/call-ui.ts` displays No answer and Close. `expireRing` can send a federated cancellation while settling locally as missed |
| Media | `assets/js/veejr/hooks/composer.js`, `hooks/shared.js`, `hooks/messages.js`, `offline_outbox.js` | `web/src/recorder.ts`, `attachments.ts`, `messages.ts`, `outbox.ts` |
| Storage | Ecto and local encrypted blobs | D1 metadata and encrypted objects in R2 |
| Interop | `docs/CLIENT_PROTOCOL_V1.md` and `protocol-fixtures` | `fixtures`, `test/crypto.test.ts`, `conformance` and `docs/SPEC_DRIFT.md` |

**Evidence.** Prior isolated Phoenix tests reproduced a stale invitation being replayed and reused, a connected callee accepting after 120 seconds before cleanup, and a call marked missed with its participant still ringing. A direct context join then emitted a peer-joined event even though a fresh web page rejected the ended call. Central's existing tests cover expiry, busy and encrypted attachment relay. Synthetic encrypted audio round-tripped using the two actual crypto modules in both directions. These observations do not establish end-to-end feature support.

**Additional regression risk.** Phoenix `receive_remote_update` currently emits a two-element joined event. `NativeCallChannel` understands it, while `CallLive` handles the three-element version. The remote participant row also needs to reflect the join. Make successful cross-server answering a prerequisite for testing voicemail. Test a normal connected conversation every time the ring flow changes.

### Decisions to ratify at kickoff

| Question | Recommended decision | Why it matters |
|---|---|---|
| Who decides timeout? | Recipient's home for every negotiated call | One winner across timers, devices and network delays |
| What ships together? | Local and federated audio plus settings, standard greeting and inline playback | A contact's host should not determine the main experience |
| How does recording begin? | Caller explicitly starts and explicitly sends | The microphone remains off during the offer and greeting |
| How is it stored? | Ordinary encrypted audio with an optional inner marker | Reuses the existing policy, outbox, attachment and retention paths |
| What is delayed? | Personal greeting, then derived mailbox. Native creation and video later | Neither a new set of friend grants nor a complete history scan blocks audio delivery |
| What if a peer is old? | Legacy calls and ordinary voice notes | Prevents a local deadline overriding a remote answer |

## 2. Sequenced work packages

Each row is a proposed reviewable unit or matching pair of pull requests. F means Phoenix, C means Central and X means cross-platform. Dependencies identify which work may proceed independently. Estimates are planning ranges in **engineer-days** for both platforms combined, including component tests. Re-estimate after X0 and the first real two-server run.

| ID | Depends on | Work and completion evidence | Estimate |
|---|---|---|---|
| X0 | None | Freeze Draft 1 examples, outcome table, time units, capability names and error cases. Build disposable two-home harness. Baseline a working federated answer and ordinary audio send both ways | 2–3 |
| F1 | X0 | Phoenix migration, finalizer, timer, replay, participant and channel fixes. Reproduce old failures as passing regression tests | 3–5 |
| C1 | X0 | D1 migration, guarded finalizer, alarm and sweep integration, answer timing, Busy button. Show race and lost-alarm tests | 3–4 |
| X2 | F1, C1 | Settings and offer API, signed operations, result delivery, discovery and mixed-version safeguards. Test authority reversal, duplicate and reordered callbacks | 5–8 |
| F3 | F1, X0 | Phoenix offer, default audio, recorder, encrypted queue and rendering in full and simple layouts. Use fixtures until X2 | 3–5 |
| C3 | C1, X0 | Central post-call panel, same recording and delivery flow, stale service-worker and session handling. Use fixtures until X2 | 3–5 |
| X4 | X2, F3, C3 | Wire the matrix, test devices and accessibility, exercise recovery, prepare migrations, feature flags, documentation and staged release | 4–7 |
| X5 | X4 | 1.1 personalized greetings, private object stores, grants, revocation, key rotation and lifecycle tests | 6–10 |
| X6 | X4 | 1.2 derived mailbox, history pagination, invalidation, played state and accessible playback controls | 4–7 |

**The core release is estimated at 23–37 engineer-days.** The two follow-ups add 10–17. These estimates assume the existing federation and audio paths work on the target browsers. They exclude Android feature development, video, infrastructure procurement and remediation of unrelated defects. Calendar time depends on staffing, device access and rollout observation. The estimates are not commitments.

### X0 · Shared contract and test environment

- Make `docs/ANSWERING_MACHINE_SPEC.md` in veejr-server the canonical proposed contract. Link from `docs/CLIENT_PROTOCOL_V1.md` and `docs/CALLS_AND_WATCH_PARTIES.md`. Reference the pinned revision in Central's `docs/ARCHITECTURE.md` and `docs/SPEC_DRIFT.md`. Track this plan as `docs/ANSWERING_MACHINE_PLAN.md`. When both sides agree, replace proposal labels with the adopted revision.
- Create matching fixtures for invite, status, cancel, each result, an encrypted sample with self copy, unknown marker, malformed descriptor, and a legacy ordinary audio payload. Place them in Phoenix `protocol-fixtures` and Central `fixtures`. Extend both fixture checks. Use disposable deterministic keys for published fixtures only. The included randomized interoperability script is a separate smoke test.
- Bring up a Phoenix test home and a local Worker with distinct authorities, isolated SQLite/D1/R2 and two accepted test friends. Add a second of each implementation for same-code federation runs. Use independent signing identities, actual signed HTTP requests and an explicit test-only relay to delay, duplicate or drop a response. Keep push, mail and production buckets stubbed. Never relax production outbound safeguards.
- Record the deployed baseline separately from planned additions. Existing capability discovery, old clients, contact selection, push dismissal, delivery consent and calls must remain usable with every rollout switch off.

## 3. Persistence and concurrency

### Proposed logical schema

Use native conventions for database keys and time types. Use integer UTC seconds on the wire. Keep the existing calls and participants as the source for membership. Names below are proposed. Use additive changes and foreign keys, with scoped cleanup on account deletion.

| Table or extension | Columns and constraints | Lifecycle |
|---|---|---|
| `answering_machine_settings` | `user_id` unique local owner, enabled, ring_seconds checked in 15/30/45/60, offer_on_busy, revision, timestamps | Missing row yields defaults. Compare revision on every update |
| `calls` additions | `ring_protocol` legacy/local_v1/federated_v1, `ring_owner` local/remote, `ring_expires_at`, `ring_decision`, `ring_decided_at`, `offer_until`, `ever_multiparty`, `cancel_requested_at`, `abandoned_at` | First decision immutable. Existing call state stays compatible. Mirror deadline may be null while awaiting invite response |
| `call_participants` addition | Nullable `ring_expires_at` per invitee | Initial callee uses the call deadline. A later local invite gets its own deadline |
| `call_resolution_deliveries` | Call FK, direction, op, revision, next attempt, attempts, acknowledged time, unique call/op/revision | Durable result and cancellation retry, include pending local event delivery if needed. No greeting bytes or keys |
| `call_cancel_tombstones` | Verified caller authority and public ID unique, expires_at | Covers cancel arriving before invite. Rate-limit and prune after 24 hours |
| 1.1 only | `greeting_versions` with owner, random version, private object key, size, state, self grant. `greeting_grants` unique version/contact with ciphertext, nonce and key fingerprints | Owner revision selects one active version. Separate cleanup for retired and abandoned objects |

Index due rings by state, ownership and deadline, pending participants by user and state, retries by next attempt, and unique public IDs. Reuse existing indexes if equivalent. Derive revision 0/1 from whether the initial decision is absent or present. Persist terminal decision and eligibility through the offer and replay windows. Keep closed call metadata under the existing retention policy thereafter. No voicemail content table or cleartext recording index.

Migrate old rows to legacy behavior, never a new voicemail entitlement. Backfill outstanding legacy deadlines from creation plus 60 seconds for the initial invite and from the participant's invitation time for later rings. Suppress stale banners on first read. Do not send retroactive prompts or missed-call notifications. Existing accepted calls and schedules must survive deployment.

### Commit algorithm

1. Load a call by scoped identity and direction. Reject unknown actors, the wrong role, untrusted peer, invalid state and unrelated call IDs. Use the same function for timers and user actions. No network request inside a DB transaction.
2. On the authoritative home only, conditionally transition an undecided two-person ring. For a due deadline choose timeout. For an earlier authorized action choose that action. Compute the current policy and multiparty guard in the guarded mutation. An early timer is a no-op and re-arms if needed.
3. Persist participant state and unique side-effect records in the same commit. In a race, return the winning record and emit no duplicate effect. A third invite must compete under the same state guard. For a local multiparty ring delegate to per-participant expiry and settlement, never to the voicemail finalizer.
4. On a mirror apply the confirmed revision exactly once. Never infer timeout from elapsed wall time. Handle cancel intent before accepting signaling. Publish terminal or joined events from the committed state, dismiss pushes and wake retry delivery. Repeated publication must be harmless by call ID and revision.
5. On process loss, reclaim due work from the database. Test a crash after the winning write and before notification. A reconnect must retrieve current state even if the notification was lost.

**Phoenix implementation.** Generate migrations via `mix ecto.gen.migration add_answering_machine_call_resolution` and later a separate greeting migration. Use SQLite immediate transactions and guarded updates with the affected-row count checked. Read the resulting decision inside the transaction. Dispatch work after commit through a supervised process. Keep a due-work recovery scan and a startup scan. The hourly janitor must delegate to the same transition or exclude negotiated rows and remote mirrors.

**Central implementation.** Add the next unused numbered D1 migration (currently 0017). Use an atomic `DB.batch` with a fresh attempt token on the guarded winning update. Gate subsequent participant and outbox writes on that winning token, and read the winner in the same batch. Include the token column on calls in this implementation. Do not perform unconditional follow-up writes or emulate interactive transactions. Register alarms after commit. If registration fails, reschedule from due work on Cron or the next interaction. Test repeated alarm delivery and the correct behavior without an alarm.

### Multi-device and restart invariants

A second device sees the same deadline. A winning answer eliminates all remaining ring prompts and leaves the joined device attached. A late Accept on a different device must not implicitly join a second participant or reopen a terminal call. Preserve explicit reconnect for already joined participants. Suppress prompts on a cancelled, superseded or unrelated call in every tab. Never re-use a stale browser event as permission to record. Simultaneous independently composed voice notes on different devices are distinct sends. Do not deduplicate them based solely on a call ID.


## 4. Repository changes

### F1 and F3 · Phoenix

| Location | Implementation details |
|---|---|
| `lib/veejr/calls.ex`, `calls/call.ex`, `calls/call_participant.ex` | Introduce a dedicated resolution module. Cover start, repeated start, join, decline, cancel, grace, settlement, add participant, pending ring, remote update and stale sweep. Reject any remote member when adding a third person. Retain the original callee for routing |
| `lib/veejr/application.ex`, `janitor.ex`, new `calls/ring_expiry.ex` | Register a named supervised scheduler. Store deadlines durably, schedule nearest due work, rescan on startup and recover overdue entries. Keep accepted-call cleanup independent |
| `lib/veejr_web/live_notify.ex`, `channels/native_call_channel.ex`, `assets/js/veejr/call_hook.js` | Pass authoritative expiry, remove fixed banner lifetime, close browser notifications, dismiss Android pushes and propagate ended hints to callers only. Handle ring replay after reconnect and the local accepted-elsewhere event |
| `lib/veejr_web/live/call_live.ex` | Match the current call ID on events, reconcile the remote participant roster and handle both joined shapes. Replace the unconditional redirect for eligible callers with a separate post-call branch. Reload by scoped call ID without rejoining. Preserve return destinations with an explicit same-site allowlist for Calls, message and simple views |
| `lib/veejr_web/live/calls_live.ex` and `components/messaging_components.ex` | Add the owner settings form, later the mailbox, and shared accessible post-call controls. Keep the current layout and scope. Give new controls stable DOM IDs. Open the correct friend even when there is no previous conversation |
| `assets/js/veejr/hooks/composer.js`, `hooks/shared.js`, `hooks/messages.js`, `offline_outbox.js` | Extract reusable audio capture and preview. Add a dedicated hook registered in `assets/js/app.js`. Share encrypted upload, sender copy, queued snapshots and playback. Ensure both message layouts render the marker. Never mount the voicemail controls inside the ignored live-call DOM |
| `lib/veejr/messaging.ex`, `lib/veejr_web/controllers/outbox_controller.ex` | Verify deduplication under concurrent submissions. If needed, add an atomic unique claim scoped to sender and submission ID with a request digest. A changed payload under the same ID must conflict. Never inspect encrypted content |

Use `<Layouts.app>` with current scope and flash, `to_form` plus `<.input>`, unique IDs, imported icons, and streams for server-side paginated rows. Use a dedicated `phx-update="ignore"` element for hook-owned media only. Use `Req` through the configured federation client. Keep key material and recording bytes away from LiveView assigns, logs and events.

### Phoenix routing and authentication

| Surface | Placement | Rationale |
|---|---|---|
| Call offer, settings under Calls, playback | Existing `/call/:public_id`, `/calls`, `/messages`, `/messages/simple` in scope `"/", VeejrWeb`, pipelines `[:browser, :require_authenticated_user]`, existing `live_session :app` | Login, key gate, current scope, presence and live notifications already apply. No new LiveView, public route or duplicate live session |
| Device settings and offer | Scope `"/api/v1", VeejrWeb.Api.V1`, `[:api, :require_api_user]`. Add `:limit_upload` to later greeting uploads | Authenticate the local device and enforce owner or original-caller checks. Keep session-independent API access |
| Browser attachment and outbox | Existing `/blobs` browser POST with auth and `:limit_upload`, authenticated browser `/outbox/*`. Later browser greeting upload uses the same protected upload scope | Cookie session, CSRF and quota protection. Do not mix browser and device credentials |
| Peer operations | Scope `"/api/federation", VeejrWeb`, pipeline `:federation` | Requires verified signing authority and existing discovery and peer budgets |
| Discovery | Extend public `/api/instance` and `/api/v1/capabilities` in place | Public software support only, no user settings |

### C1 and C3 · Central

| Location | Implementation details |
|---|---|
| `src/calls/calls.ts`, `timers.ts`, `delivery.ts` | Guard state writes, load current participants, persist authority and deadline. Route mirror expiry to status. Stop sending legacy cancellation on negotiated timeout. Extend internal event types for caller-only hints |
| `src/realtime/hub.ts`, `session.ts`, `src/maintenance.ts` | Reuse CallTimer, UserHub and the current socket topic. Add reconciliation and result-retry timers. Replace raw stale-call updates for eligible rows. Keep independent party, grace and third-person timers working |
| `src/api/calls.ts`, `src/api/capabilities.ts`, `src/worker.ts` | Add owner settings and scoped offer handlers under the existing API mount. Attach `requireAuth` per route. Use `apiError` and `noStore`, with explicit account checks |
| `web/src/calls.ts` and `call-ui.ts` | Retain the original recipient across cleanup, add Busy, submit Accept on click, buffer early signaling, close chat, screen sharing and all tracks before voicemail. Invalidate late media promises. Support recoverable offer state without a second call |
| `web/src/recorder.ts`, `messages.ts`, `attachments.ts`, `outbox.ts` | Parameterize the 10-minute general recorder with a 120-second voicemail limit. Add review before sending. Use the existing encrypted `extra` path for the marker. Persist exact retry keys instead of generating fresh ones per attempt. Isolate caches by account, origin and blob identity |
| `src/messaging/send.ts`, `blobs.ts`, `src/federation/outbox.ts` | Keep ordinary batch semantics and R2 linkage. Prove session-scoped idempotency, orphan cleanup, relay and quota behavior. No core R2 bucket or public route addition |

Ship the Preact changes through the current build. Check the service worker for stale clients, cached API responses and a fallback during upgrade. A cached app that knows nothing about voicemail must still make calls. Update the privacy page and architecture notes to reflect deadline and offer metadata.

### X2 · Shared federation tasks

- Phoenix changes span `lib/veejr/federation.ex`, `federation/client.ex`, the federation, instance and capabilities controllers, and `router.ex`. Existing success handling discards response values in some paths. Add typed snapshot responses for new operations without changing the existing `{"ok":true}` routes. Preserve peer verification, response limits and error shapes.
- Central changes span `src/api/federation.ts`, `src/calls/federation.ts`, `src/federation/client.ts` and `src/calls/calls.ts`. Register new handlers through the existing signed dispatcher. Validate response fields and size, check blocked peers and return the snapshot via the structured result. Never accept a client-supplied peer authority as trusted.
- Both implementations must persist attempts before network I/O, tolerate result-before-response ordering, retry with fresh signatures and share the same role checks. A retry of a known ID from a different peer must not expose whether someone else left a message.
- For legacy interoperability, distinguish `remote user offline` from `home unreachable`. Do not advertise a new generic envelope kind. Continue to route ordinary federated delivery through existing message protocols and normal acceptance. Account moves invalidate outstanding offers and grants. Re-resolve the contact before any later call.

### X5 and X6 · Follow-up tasks

For personal greetings, first ship owner self-preview and reset behind a separate switch. Add private storage on both implementations, grants and friendship-change handling. Then wire the negotiated greeting fetch and fallback tests. Check Base64 expansion against both request limits and test a long friend list. No greeting-specific blocker may prevent the standard greeting.

For the mailbox, add incremental indexing, contact/date filtering and a direct link to the original conversation. Test access to older accepted history, key rotation, archive removal, recipient erasure and multi-account use. Avoid a new server-readable voicemail flag. Separately scope Android work with the same API contract, microphone lifecycle and backward-compatibility fixtures.

## 5. Acceptance and verification

### Required topology matrix

| Run | Caller → recipient | What must be proven |
|---|---|---|
| T1 | Phoenix → same Phoenix | Full and simple UI, first conversation, offline callee and live ring dismissal |
| T2 | Central → same Central | Alarm, reconnect, encrypted R2 upload and private playback |
| T3 | Phoenix → Central | Central controls deadline. Phoenix stores the recording. Central accepts, relays and decrypts it |
| T4 | Central → Phoenix | Phoenix controls deadline. Central stores the recording. Phoenix accepts, relays and decrypts it |
| T5 | Phoenix → other Phoenix, Central → other Central | Signed protocol without relying on implementation differences |
| T6 | Updated ↔ older peer, older client on new home | Existing calls, normal audio and decline paths. No negotiation with a legacy peer. An old caller UI ignores any hint. No duplicate invitation or broken rendering |

For T1–T5 run the full common outcome table. For T3 and T4 additionally run every network fault below in both directions. Use one sender, one intended recipient, a second device for that recipient and an unrelated account. In every successful send verify one sender copy, one recipient copy, one linked encrypted blob, identical decoded test bytes, correct conversation and no extra identities. Re-run Busy and Reject separately.

### Release tests

| ID | Exercise | Required result |
|---|---|---|
| R01 | At 30 seconds, try Accept at 29, 30 and 31 seconds with the scheduler delayed | Only the first can win. The others return the committed timeout. No stale join events |
| R02 | Race Accept, Busy, Reject, Cancel and timer from independent connections. Repeat timer, restart mid-commit, reload two tabs | One durable decision. No simultaneous live call and voicemail. No repeated prompt after cancellation |
| R03 | Offline user reconnects before and after the deadline. Restart Phoenix, lose an alarm in Central, trigger sweep and redial | Original expiry persists. No late replay or reuse. All ring notifications close |
| R04 | Disable feature or Busy, revoke a friend, block a host, change keys, move account, attempt another user's offer ID | No unauthorized offer, greeting or send. Existing intended conversation remains unchanged |
| R05 | Group invitation, invitee declines, guest, active call disconnect, accepted before microphone prompt, started schedule and unstarted schedule | Only an eligible unanswered one-to-one call can produce the offer |
| R06 | Drop invite reply, duplicate invite, cancel before invite, duplicate callback, replay stale signature, spoof authority, inject legacy join, reverse response order | One ring at most. Reject incorrect role and conflicting revision. Recover through status. No legacy retry |
| R07 | Lose result and status, skew clocks, isolate either home, reconnect, deliver late accepted event, hang up while uncertain | No guessed offer. Stale mirrors eventually release. No reopened media. Redial succeeds |
| R08 | Record, pause device, deny microphone, dismiss during permission, stop immediately, exceed time or bytes, lose audio track, navigate and sign out | Zero recording before explicit start. Zero call tracks during greeting. No automatic sending. No continuing device use |
| R09 | Upload succeeds but reply is lost. Repeat batch, retry after refresh, use two tabs, hit quota, change device session and rotate keys | One committed batch per confirmed submission. No silent duplicate or false success. Orphans cleaned up |
| R10 | Recipient consent required, automatic, silent, decline, blocked key, origin unavailable after send, attachment expired or removed | Policy unchanged. Generic pushes only. Correct retry, visibility and deletion behavior |
| R11 | Legacy ordinary audio, invalid marker, unknown version, forged handle, tampered bytes, unsupported codec, remote URL mismatch | No mistaken voicemail, unsafe render, cross-origin credentials or playback of unauthenticated bytes |
| R12 | 1.1 missing or oversized greeting, failed grant, new friend, revocation, key rotation, replacement, failed object deletion | Default works in bounded time. No other grant disclosed. Recovery and cleanup succeed |
| R13 | 1.2 large history, second account, locked screen, play on one device, remove, archive and export | No cross-account data. Honest partial count, device-local played state and correct removal |

### How to run the gates

1. **Current crypto smoke test.** From the Phoenix checkout run `node --experimental-strip-types scripts/verify-voicemail-interop.mjs "<Phoenix root>" "<Central root>"` using Node 24 with Central's existing dependencies installed. No login, network, production keys or database is used. It checks the proposed marker and synthetic audio in both directions. It does not simulate HTTP, a browser or the new state machine.
2. **Phoenix.** Read the relevant Mix task help. Extend `test/veejr/calls_test.exs`, `three_way_calls_test.exs`, `test/veejr_web/live/call_live_test.exs`, `calls_live_test.exs`, both message layout suites, `native_call_channel_test.exs`, federation tests and `test/js/call_hook.test.mjs`. Use an injected clock, supervised processes, isolated SQLite, PubSub assertions, stable DOM selectors, Req.Test, mock media and no sleeps. Run focused suites then `mix precommit` in the development checkout.
3. **Central.** Extend `test/calls.test.ts`, `federation.test.ts`, `messaging.test.ts`, `crypto.test.ts`, `web-messages.test.ts` and `media-kind.test.ts`. Add race, alarm and client tests with the SQLite D1 stand-in, in-memory R2 and stubbed hubs. Run `npm run check` and `npm run build:web`. Validate alarm recovery, concurrent D1 writes and R2 lifecycle against a nonproduction Worker as well.
4. **Contract.** Extend Central's `conformance` runner with a capability-aware answering-machine suite and a paired-home driver. Run existing public, session and flows suites against both implementations with throwaway accounts. Session tests revoke sessions and flows write fixtures. Respect login budgets. The current harness alone cannot certify T3 or T4. Record skips separately from passes.
5. **Device and network checks.** Test desktop Chrome, Firefox and Safari, Android Chrome and iOS Safari with physical microphones. Include WebM to MP4-preferring devices and the reverse. Verify playback, keyboard and screen-reader operation, mobile background behavior, blocked autoplay and camera-off operation. Capture redacted test evidence by build, topology and scenario. Inspect HTTP, WebSocket, push, logs and persistence for accidental plaintext. A successful byte round-trip does not guarantee codec support.

## 6. Release, monitoring and rollback

1. **Prepare.** Recheck both main branches and current migration numbers. Deploy additive schema before readers or writers. Rehearse on isolated test data. Save existing deployment versions and rollback instructions. Document all extensions, limits, privacy changes and known device limitations. Follow Central's release-version policy for production changes.
2. **Harden calls first.** Release timeout, replay and participant consistency fixes independently with voicemail disabled. Verify accepted calls, decline, cancellation, third-party invitees, reconnection, Android push expiry and legacy federation. Do not combine a failing baseline with the new feature.
3. **Deploy dormant support.** Install readers, authenticated settings and signed handlers on both sides. Keep outbound negotiation and user prompts disabled. Enable inbound discovery only after dual-server conformance. Enable outbound negotiation for a controlled pair of test homes first. Activate the caller UI after T1–T6 and R01–R11 pass. Roll out 1.1 and 1.2 with separate gates.
4. **Observe.** Monitor aggregate deadline-to-event time, unresolved calls, stale replay, reason mismatches, status and result retry counts, recorder failures, batch replays, failed relay, orphan bytes and storage growth. Use synthetic checks for playback and duplicates. Avoid associating user identities with outcomes or reporting voicemail contents. For capacity planning, 1,000 clips averaging 60 seconds at 32 kbit/s are about 240 MB before container overhead, encryption and retention. Actual codec rates vary. Measure stored bytes on each sender home.
5. **Stop conditions.** Pause expansion on any authorized live answer also receiving a prompt, stale ring reappearing, wrong recipient, duplicate committed batch, unapproved capture, plaintext leakage or baseline call regression. Investigate sustained deadline misses or increased delivery failures against the pre-release baseline.
6. **Roll back safely.** Disable new offers and outbound negotiation first. Stop advertising support, continue honoring already negotiated calls, final decisions and retries through the drain window, then disable inbound initiation after cached discovery expires. Preserve status and cancel for existing attempts through the replay window. Never downgrade an in-flight call. Retain additive columns, encrypted messages and ordinary playback. If a security issue requires immediate shutdown, suppress offers, stop media, fail uncertain calls closed and keep ordinary messaging available. Disable personal greetings separately if necessary.

### Definition of done

Core release requires a signed-off decision table, both migration rehearsals, paired implementation reviews, all core tests in both directions, device evidence, verified legacy behavior, no unexplained skipped required checks, a working rollback rehearsal and updated user and operator instructions. Neither a passing crypto test nor a single successful same-instance demonstration replaces this evidence.
