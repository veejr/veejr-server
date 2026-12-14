# Answering machine release progress

**14 December 2026 · Phoenix and Central**

Core 1.0 shipped in Phoenix 0.4.48 and Central 0.4.0. **1.1 personalized greetings** shipped independently in Phoenix 0.4.49 and Central 0.5.0. Both live discovery endpoints advertised greeting support while the inbox was off. **1.2 voicemail inbox** targets Phoenix 0.4.50 and Central 0.6.0 with a separate switch. See the [verification record](ANSWERING_MACHINE_VERIFICATION.md) for staging coverage and limitations.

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
| Personal recorded greetings | 1.1 shipped on both homes. Record up to 20 seconds, preview, replace or reset. Each eligible friend receives an encrypted grant. Missing or invalid audio falls back to standard. | Finish physical device checks. Refresh sharing after unlock outside settings and verify account moves, key changes and cleanup. |
| Configurable answering delay | Shipped early in 1.0. Options are 15, 30, 45 and 60 seconds. The default is 30. | Retest all four choices on each recipient home. A change must apply to the next call without altering an active ring. |
| Dedicated voicemail inbox | 1.2 passed paired staging under Calls. Incoming and Sent page through authorized messages after unlock. Playback, reply and open conversation are available. | Contact and local-date filters cover loaded history. Exercise long histories and changes across devices. |
| Unheard voicemail counter | Counts incoming, eligible messages only. Indicates partial history, updates when playback advances and retains an opaque per-account marker locally. | Verify two physical devices and storage-denied sessions. |
| One-click callback | Both cross-home directions rang the intended peer during synthetic double-tap tests. Same-home tests verify call reuse and rejection after friendship removal. | Check microphone and camera interruptions on phones. |

**Where to try it.** On Phoenix, open **Calls** and unlock voicemail. On Central, open **You → Answering machine**. Choose **Personalize greeting**, record a take, then choose **Use greeting**. Open **Calls → Voicemail** on either home for the inbox. Reopening unlocked greeting settings currently refreshes sharing. A new friend may hear the standard greeting until that happens.

## Phase 3 — Extended functionality

| Feature | Completion | Next decision or test |
|---|---|---|
| Federated answering machines | Core audio shipped early in 1.0. Both directions passed public HTTPS staging. Federated personal greetings passed public HTTPS in both directions. | Repeat with an older installed 1.0 browser. |
| Native Android integration | Planned. Browser tests on Android are separate from native integration. | Design the native missed-call offer, unlock, microphone permission, preview, encrypted queue and playback. Prove compatibility with both homes. |
| Video voicemail | Planned. Current voicemail is audio only. | Agree on camera consent, duration, byte limits, codecs and fallback before a two-home prototype. |
| Optional caller-specific greetings | Planned. The current model shares one recording using separate grants. | Define contact selection, precedence, default behavior and revocation. Test that one friend cannot obtain another friend’s recording. |

## Remaining checks

1. Use Android Chrome and iPhone Safari on Wi-Fi and mobile data. Test microphone denial, interruptions and reconnects. Record hardware, OS, browser version, direction and audible results. Synthetic audio does not establish these outcomes.
2. Check moves, key changes and newly accepted friendships. Owners currently refresh grants by reopening unlocked greeting settings.
3. Exercise large histories, archive changes across devices, quota and expiry. Visible unlocked inboxes refresh on focus, reconnect and a 45-second interval. The local count refers to playback in the inbox on that device.
4. Continue native Android integration. The separate veejr-android prototype recognizes decrypted voicemail in conversation bubbles and reuses attachment playback. Native offer lookup, recording and encrypted send remain open.
