# Answering machine progress and next steps

**14 December 2026 · veej_fable (Phoenix) and veejrcentral (Cloudflare)**

**Phase 1 shipped on both homes. Phase 2 is in development. Phase 3 federation shipped early.** The next milestone is a private HTTPS test of personalized greetings in both directions. The inbox can follow independently.

The phases below group features by user experience. The release numbers identify delivery milestones. **1.0** shipped in Phoenix **0.4.48** and Central **0.4.0**. **1.1** covers personal greetings and **1.2** covers the inbox. Both are on the local `codex/greetings-and-voicemail` branches, behind separate switches that default off. The [specification](ANSWERING_MACHINE_SPEC.md) describes the target. The [verification record](ANSWERING_MACHINE_VERIFICATION.md) separates earlier staging results from local tests.

## Phase 1 — Basic answering machine

| Feature | Completion on both homes | Remaining checks |
|---|---|---|
| Reliable ring timeout | Shipped in 1.0. The recipient’s home decides the outcome once. Timeout and eligible Busy can produce an offer. Answer, decline and cancellation suppress it. | Repeat the 29/30/31-second boundary, two-device races and recovery after a missed alarm. |
| Standard greeting and beep | Shipped in 1.0. The caller hears the greeting, then chooses **Start recording**. A tone precedes capture when the browser supports it. | Confirm audible tone, microphone permissions and audio routing on physical phones. |
| Record, preview and send encrypted audio | Shipped in 1.0. Review, re-record, discard or send up to two minutes through the encrypted outbox. | Exercise interruptions, storage limits and retries with multiple tabs. |
| Delivery into the existing conversation | Shipped in 1.0. The recipient uses the normal acceptance and unlock flow. The sender retains a history copy. | Check removal, expiry and legacy clients. A send acknowledgment alone does not establish playback. |
| Same-instance one-to-one calls | Shipped in 1.0 for accepted friends on either home. Group and guest calls are excluded. | Complete the same-home full and simple interface checks, including an offline recipient. |

**Evidence.** The [1.0 Cloudflare run](ANSWERING_MACHINE_VERIFICATION.md#final-cloudflare-staging-round) verified Busy, timeout, decline, cancellation during an outage and redial over direct HTTPS. All four expected voicemail playbacks matched the sender previews. That run used desktop browsers and synthetic media. The [remaining release checks](ANSWERING_MACHINE_VERIFICATION.md#outstanding-release-checks) still apply.

## Phase 2 — Personalization

| Feature | Completion on both homes | What closes the item |
|---|---|---|
| Personal recorded greetings | 1.1 works locally. Record up to 20 seconds, preview, replace or reset. Each eligible friend receives an encrypted grant. Missing or invalid audio falls back to standard. | Pass the HTTPS and device checks below. Refresh sharing after unlock outside settings and verify account moves, key changes and cleanup. |
| Configurable answering delay | Shipped early in 1.0. Options are 15, 30, 45 and 60 seconds. The default is 30. | Retest all four choices on each recipient home. A change must apply to the next call without altering an active ring. |
| Dedicated voicemail inbox | 1.2 works locally under Calls. Incoming and Sent page through authorized messages after unlock. Playback, reply and open conversation are available. | Add contact and date search. Test long histories, account switching and automatic updates after acceptance, archive, removal or expiry. |
| Unheard voicemail counter | Partial. Each incoming item shows **Unheard on this device** or **Played**. The displayed total counts loaded items, including played messages. **An aggregate unheard counter is still missing.** | Count eligible incoming items only, mark partial results while older pages remain, and update after playback advances. Test refresh, expiry, sign-out and a second device. |
| One-click callback | Wired locally in 1.2. **Call back** starts an ordinary call to the current contact. The browser test has not verified this action end to end. | From a received voicemail, start one call to the correct friend locally and across homes. Verify rejection after friendship removal and prevent duplicate calls on repeated taps. |

**Where to try it.** On Phoenix, open **Calls** and unlock voicemail. On Central, open **You → Answering machine**. Choose **Personalize greeting**, record a take, then choose **Use greeting**. Open **Calls → Voicemail** on either home for the inbox. Reopening unlocked greeting settings currently refreshes sharing. A new friend may hear the standard greeting until that happens.

## Phase 3 — Extended functionality

| Feature | Completion | Next decision or test |
|---|---|---|
| Federated answering machines | Core audio shipped early in 1.0. Both directions passed public HTTPS staging. Federated personal greetings passed locally only. | Verify the new signed greeting fetch in both directions and standard fallback with a 1.0 peer. |
| Native Android integration | Planned. Browser tests on Android are separate from native integration. | Design the native missed-call offer, unlock, microphone permission, preview, encrypted queue and playback. Prove compatibility with both homes. |
| Video voicemail | Planned. Current voicemail is audio only. | Agree on camera consent, duration, byte limits, codecs and fallback before a two-home prototype. |
| Optional caller-specific greetings | Planned. The current model shares one recording using separate grants. | Define contact selection, precedence, default behavior and revocation. Test that one friend cannot obtain another friend’s recording. |

## Next steps in order

1. **Prepare isolated staging.** Use disposable homes and signing identities. Apply Phoenix `20261214062035_add_private_greetings.exs` and Central D1 `0018_private_greetings.sql` before running the new code, even with features off. Keep the 1.0 switch enabled. The [development checks](ANSWERING_MACHINE_VERIFICATION.md#local-development-checks-for-11-and-12) list the feature and preview switches.
2. **Update the staging harness.** Central’s `conformance/stage/config.mjs` currently enables only the base feature. Add independent opt-ins for greetings and the inbox. Allow the signed `POST /api/federation/am_greeting` in the [direct gateway](../scripts/answering_machine_gateway.mjs) and, for polling runs, the [inbox bridge](../scripts/answering_machine_inbox.exs). Recheck denial of anonymous and unrelated requests. Keep the gateway restricted to the paired home.
3. **Prove 1.1 over HTTPS.** Start with greetings enabled and the inbox off. For Busy and timeout, compare the caller’s decrypted greeting with the owner’s preview in both directions. Verify reset, replacement, revoked access, missing grants, damaged audio and the two-second fallback. Confirm the standard greeting still allows recording. Repeat with the inbox enabled for the combined browser run.
4. **Test physical devices.** Use Android Chrome and iPhone Safari. Swap caller and recipient, try Wi-Fi and mobile data, deny then grant microphone access, background the browser and reconnect. Record device, OS, browser, build IDs, direction, outcome and failures. Require audible playback, no recording during the greeting, one delivered message and no prompt after an answered or declined call.
5. **Finish and release independently.** Close the 1.1 sharing and lifecycle checks before enabling personal greetings. Complete the counter, inbox refresh and callback tests for 1.2 separately. Run [T1–T6 and R01–R13](ANSWERING_MACHINE_PLAN.md#5-acceptance-and-verification), record gaps and rehearse disabling each switch while preserving ordinary encrypted messages. Update this page with the release versions and evidence when each milestone ships.
