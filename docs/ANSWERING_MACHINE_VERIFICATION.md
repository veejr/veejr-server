# Answering machine verification

See [phase completion and next steps](ANSWERING_MACHINE_PROGRESS.md) for the current status of both homes.

## Release 1.0

**13 December 2026 · Phoenix 0.4.48 and Central 0.4.0.** The offline upgrade, mixed-version calls, rollback and restore passed. This record covers verification before rollout. The remaining checks below are open.

## Results

| Check | Evidence |
|---|---|
| Phoenix `mix precommit` | 854 Elixir tests and 245 JavaScript tests passed. The paired test ran with Central mounted. The protocol fixture matched. |
| Central `npm run check` and `npm run build:web` | Both type checks passed. 234 tests passed with zero skipped. The shared fixture matched Phoenix and the client built. |
| Paired HTTP | Signed calls in both directions. All required public checks passed. Session and message flow suites reported no failures or skips on either home. The paired run only enforces required public checks. |
| Faults | Losing the invite reply produced one negotiated invitation, followed by signed status. No legacy retry. A lost Busy result recovered on reconciliation. Failed status withheld the offer. Blocking cancellation while allowing a late answer kept cancellation pending until recovery, then both homes ended the call without a recording offer. |
| Feature switch | Disabling either home preserved existing decisions, stopped new negotiation and suppressed stale recording hints. Both directions used one legacy invite. Recovery allowed a fresh negotiated call. |
| Message integrity | The crypto smoke test passed both ways, including sender copy, unrelated key and tamper checks. The rollback test retried uploads and batches with their original keys and checked one copy per account and byte-identical decryption on each version. |
| Earlier staging | Direct public HTTPS federation and the mobile walkthrough preceded the latest cancellation fix. The tester reported success. Device model, browser version and individual scenarios were not recorded. Repeat the physical-device checks on the final build before rollout. |

## Final Cloudflare staging round

**13 December 2026 · Direct HTTPS passed.** Central ran as an isolated workers.dev deployment with a fresh D1 database through migration 0017, private R2 and real UserHub and CallTimer Durable Objects. The Worker version was `e4e92686-6c8b-4684-ab94-308cad6775b5`. Phoenix used a disposable SQLite database and a restricted HTTPS gateway. The previous staging pair and production were separate. Both branches included the cancellation fix.

Windows Chrome 159.0.8154.58 and touch-emulated Edge 159.0.4402.55 used synthetic cameras and microphones. The staging client and test gateway temporarily returned HTTP 503 for outgoing `am_cancel` requests in the outage exercise. All other traffic followed the normal signed path. No fault control was exposed over HTTP. The interruption was disabled after the test.

| Exercise | Result |
|---|---|
| Isolation | Twelve local gateway denials passed. Anonymous requests for the public Phoenix root, login, account and instance routes returned 404. The private Worker gate passed before the test accounts were paired. |
| Busy and 15-second expiry | Each outcome produced a recording in each direction. All four recipient playbacks advanced and matched the sender preview by SHA-256. The tests covered microphone denial and retry, no active tracks during greeting, and one offline send from Central that completed on reconnect. |
| Decline | Both directions ended with no recording prompt. |
| Cancel during an outage | Block cancellation, let the other home answer, then restore transport. In both directions the original decision remained accepted, the call ended on both homes, no voicemail appeared and the browsers released their media tracks. |
| Redial | Each home started a new call successfully. Both browsers received nonzero audio and video bytes over WebRTC on each call. Normal hangup released tracks and produced no offer. |
| Concurrent responses | Two independent Central browser sessions sent Answer and Busy for the same incoming call. Busy won, both rings cleared, and Phoenix displayed one prompt. This samples one ordering. |

**Reconciliation.** Each home had 12 calls, including three Busy decisions, three timeouts, two declines and four answered calls that ended. One of the timeouts was an extra attempt when the browser driver dismissed Phoenix's exit confirmation. The corrected test accepted the dialog and ran the two outage cases. Eleven planned calls completed. D1 recorded zero offers on accepted or explicitly declined calls.

Before further phone testing, each database held four distinct message batches, six envelope rows and two linked uploads. Both reported zero active calls, pending decision retries, queued outbound deliveries and unreferenced uploads. These counts verify the test data at that instant. They do not measure long-term object expiration.

## Reproduce the upgrade and rollback

Use disposable Linux checkouts with network access limited to loopback. Reserve 4017, 4018 and 8702. This run used Elixir 1.20 on OTP 28, Node 22.23.3, preinstalled test dependencies and no deployment credentials. The harness creates ephemeral test accounts and databases. Discard the environment after the run. Never use a production checkout, database or bucket.

Set `F` and `C` to absolute paths to the current Phoenix and Central checkouts. Prepare empty scratch directories for the pre-feature sources. Install the same Phoenix test dependencies into both Phoenix copies before isolating the network. The previous Worker uses Central's installed dependencies.

```sh
set -eu
export MIX_ENV=test
scratch=$(mktemp -d)
mkdir "$scratch/phoenix" "$scratch/central"
git -C "$F" archive 9d99250 lib config mix.exs mix.lock priv/repo test/support | tar -xf - -C "$scratch/phoenix"
git -C "$C" archive c69301c src package.json | tar -xf - -C "$scratch/central"
ln -s "$C/node_modules" "$scratch/central/node_modules"
cp -a "$F/deps" "$scratch/phoenix/deps"
(cd "$F" && mix compile)
(cd "$scratch/phoenix" && mix compile)
node --experimental-strip-types "$C/conformance/answering-machine-rollback.mjs" "$F" "$scratch/phoenix" "$scratch/central"
```

1. Start the previous code with existing schemas, generate two friends on each home and complete a federated Busy call. Upgrade both databases. The old call must remain declined with no new decision or offer.
2. Store one encrypted sample per home. Retry both writes. Verify both histories and decrypt the original attachments using the same sessions.
3. Exercise Phoenix against another Phoenix and against Central. Try Busy, answer and hangup in both directions. Verify that pending calls and retries drain before changing code.
4. Revert Phoenix, then Central. Restore Phoenix, then Central. Check legacy signalling in both mixed configurations, previous-to-previous calls, and renewed negotiation after restore. Keep the new columns and retained data throughout.

The harness starts real Phoenix endpoints and switches between Worker modules with the same SQLite D1 adapter and in-memory R2 bucket. It checks API data and state. A deployed Worker rollback, Durable Object upgrade and physical audio playback require separate evidence. See [operator instructions](ANSWERING_MACHINE.md#pausing-and-resuming-a-rollout).

## Outstanding release checks

The [acceptance plan](ANSWERING_MACHINE_PLAN.md#5-acceptance-and-verification) lists all scenarios. The checks above cover parts of each topology. Do not mark the entire matrix complete.

| Scope | Remaining evidence |
|---|---|
| T1–T6 | Full and simple UI, same-home and same-implementation outcome tables, two recipient devices, an unrelated account and previous browser client rendering. |
| R01–R03 | Exact 29/30/31-second boundaries, more concurrent response orderings, process interruption during a decision and recovery after a missed deployed alarm. |
| R04–R07 | Account moves, blocked hosts, outages beyond the retry window and clock skew in both directions. |
| R08–R11 | Firefox, Safari, physical Android Chrome and iOS Safari, cross-codec playback, backgrounding, microphone interruptions, accessibility, quota and multi-tab retries, relay expiry and R2 cleanup. |
| Release review | Review the decision table, privacy evidence and both implementations. Save production version identifiers before any future rollout. |

## 1.2 direct HTTPS verification, 14 December 2026

The same private pair ran with both switches enabled. Busy and timeout
passed in both directions. Chrome and Edge verified the exact received
audio, the decrease in the incoming unheard counter after playback,
persistence across refresh, Sent, and a call back to the opposite home
with repeated taps. The test database had zero pending retries. Disabling
only greetings on Central preserved standard delivery, playback, the
inbox and callbacks in both directions. Physical devices remain unverified.

## 1.1 direct HTTPS verification, 14 December 2026

A fresh Worker, D1 through 0018, private R2, Durable Objects and a test Phoenix
database ran with greetings on and inbox off. The gateway passed 19 negative
checks and both routing checks. Anonymous public reads were denied. Chrome
and Edge used synthetic media. Busy and 15-second timeout passed in both
directions, including microphone denial and retry, Central offline send,
owner-to-caller greeting digest equality, and advancing message playback with
matching bytes. Explicit rejection on either home suppressed recording.
Reset on both homes restored the standard greeting and allowed recording,
sending and playback in both directions.

The first harness runs exposed two test races. Awaiting a browser promise
inside a polling predicate could select an empty player, and a previous
unread dot could select an older clip. The completed checks used a resolved
digest for Phoenix and waited for one new accepted Central message.
No physical device pass is inferred. New-friend sharing still refreshes in
unlocked greeting settings. The existing dependency lock generated Hex
advisories during setup, including Mint and Phoenix. Review separately.

## Local development checks for 1.1 and 1.2

**14 December 2026 · Local branches only.** Phoenix `mix precommit` passed 855 Elixir and 245 JavaScript tests. Central `npm run check` passed 235 tests and `npm run build:web` succeeded. The two-home crypto check passed in both directions. The results below cover the development branches and do not extend the earlier public HTTPS evidence to personal greetings or the inbox.

The greeting and inbox switches default off. Run the new migration even for
a dormant deployment because export and cleanup use the private tables.
With `VEEJR_ANSWERING_MACHINE=1` set, use `VEEJR_PERSONAL_GREETINGS=1`
and `VEEJR_VOICEMAIL_INBOX=1` independently. The paired disposable preview
scripts use `AM_GREETINGS=1` and `AM_INBOX=1` instead. See the Central
`conformance/README.md` for the three-terminal setup.

- On Phoenix, open Calls and unlock voicemail. On Central, open You and
  find Answering machine. Record and preview a personal greeting, then
  choose Use greeting. Reset with Use standard greeting.
- Audio is encrypted once per version and kept in private SQLite or D1
  rows. Per owner there is at most one active and one staged recording,
  each limited to 256 KiB of encrypted audio before base64 encoding.
  The owner's export includes the active encrypted recording and self
  grant. Moving to a new handle requires a new publication. Old grants
  are bound to the original identities.
- Eligible friends get individual grants. Reopening unlocked greeting
  settings refreshes sharing after changes. Until then, a newly added
  friend hears the standard greeting. Revoked friends lose server access
  immediately and can retain previously downloaded copies.
- The inbox scans authorized history by page after unlock. It keeps
  metadata in memory, marks played locally and rechecks the envelope
  before loading audio. Use Load older messages for further history.
  Display-limited messages are skipped. Refresh rechecks recent changes.
- Local tests used synthetic audio with Chrome and Edge for Busy, and
  Firefox and Chrome for timeout and offline retry. Both directions
  passed greeting and message byte comparisons, playback and inbox
  checks. The crypto test also exercises 26 recipients and tampering.
- Still open are public HTTPS tests for this build, Safari, physical phones,
  automatic refresh outside settings, account migration and full inbox
  invalidation across devices. The Windows WebKit test environment lacked
  microphone recording support and failed WebM playback in a 1.0 check.
  This does not establish how Safari behaves on an iPhone.
