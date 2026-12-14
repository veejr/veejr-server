# Answering machine · v1

This guide covers the shipped 1.0 release. See [phase completion and next steps](ANSWERING_MACHINE_PROGRESS.md) for the development builds of both homes.

The browser offers a private voice message after an unanswered one-to-one call between accepted friends. A recipient can enable or disable offers, choose 15, 30, 45 or 60 seconds, and decide whether Busy permits a message. The defaults are 30 seconds with both switches on once the operator enables this feature. Disabling offers restores 60 seconds on the next call. The owner can still decline without an offer.

## Local setup

1. Use isolated test instances, fresh accounts and separate signing identities. The Phoenix migration is `20261213134747_add_answering_machine_call_resolution.exs`. Run `mix ecto.migrate` against the development database. Central uses `0017_answering_machine.sql` and `npm run db:migrate:local`. Migrate both databases before starting the new code, including when the switch is off.
2. Set `VEEJR_ANSWERING_MACHINE=1` in the Phoenix process environment and in the local Worker configuration. Rebuild the clients and restart the homes. Leave it unset for the existing behavior. Confirm each home advertises `extensions.answering_machine` at `GET /api/v1/capabilities` and `federation_extensions.answering_machine` at `GET /api/instance`, both equal to 1.
3. In Phoenix, open **Calls**. In Central, open **Settings**. Set a short ring time on the receiving account. Try Busy, Decline, Answer, cancel and timeout with the two accounts on one home and then with each home as caller. An older peer gets the existing call protocol. Do not retry a negotiated invitation as a legacy invitation.
4. Choose **Leave a voice message** to recheck the offer and hear the standard greeting. Choose **Start recording** to request a fresh microphone stream, then stop, review and send. The recording is capped at two minutes and the smaller of 5 MiB and the local blob limit minus encryption overhead. Verify playback after unlocking and accepting the message if required. Test retry after going offline with an unlocked tab. A sent message has been acknowledged by the sender's home. This does not confirm delivery or playback.
5. To pause rollout, unset the switch and restart. Keep the additive schema. New calls revert to legacy setup. Existing negotiated calls can still settle. Sent messages remain ordinary encrypted attachments.

## Independent rollout

Apply Phoenix `20261214062035_add_private_greetings.exs` and Central
`0018_private_greetings.sql` before using this build. Keep the 1.0 switch
on. For 1.1 set `VEEJR_PERSONAL_GREETINGS=1`. Verify
`answering_machine_greetings` in client and federation discovery and test
a recording in each direction. For 1.2 set `VEEJR_VOICEMAIL_INBOX=1`
independently. Open Calls, unlock and check the device-local count,
Incoming, Sent, playback and Call back. Disable either switch separately
and restart or redeploy to pause it. Retain the additive tables and
encrypted messages. New friends hear the standard greeting until the owner
reopens unlocked greeting settings to refresh sharing.

## Shared contract

- Authenticated `GET /api/v1/me/answering-machine` returns `enabled`, `ring_seconds`, `offer_on_busy`, `greeting` (standard) and `revision`. PUT the complete object to that path. An obsolete revision gives 409 and invalid settings give 422.
- Authenticated `GET /api/v1/calls/{call_id}/answering-machine` is caller-only. Recheck friendship, keys, policy and the five-minute offer window. A remote offer also needs a successful status check against the recipient home. A socket `ended` hint is advisory. Reject, cancellation, successful answer, guest calls and group calls do not qualify.
- Signed POSTs under `/api/federation/` use `am_invite`, `am_status`, `am_cancel` and `am_result`. The recipient home sets the UTC deadline and decides the ring. At or after that second, timeout wins. A mirror only applies the matching remote snapshot. Revision 0 is pending and revision 1 is final. Retain the initial decision across subsequent hangup. Early cancellations are scoped to signing authority and call ID for 24 hours.
- Settings live on users. Resolution, scheduled retry time and cancellation intent live on calls. Phoenix serializes decisions in SQLite immediate transactions and scans due work every second. Central gates D1 batch writes with a unique decision token and uses CallTimer alarms plus scheduled maintenance. Retry and recovery use the existing call ID.
- The recording uses the existing encrypted outbox with a pinned recipient and sender copy. The v1 message contains one audio attachment and `voicemail: {v: 1, call_id}` inside the sealed payload. Unknown markers fall back to normal message rendering. The server sees call and delivery metadata. No call media is recorded. The operator switch controls offers and does not prevent an ordinary voice note.

## Verification

Run `npm run check` and `npm run build:web` in Central. Set `VEEJR_SERVER_DIR` to the Phoenix checkout for the shared v1 fixture check. Run `mix precommit` in Phoenix. With Node 22.13+ and Central dependencies installed, set `VEEJR_CENTRAL_TEST_ROOT` to the absolute Central checkout and run `mix test test/veejr/paired_machine_test.exs` in an isolated environment with loopback ports 4000 and 8701 free. Without that variable the paired test is skipped.

The paired test starts a supervised Phoenix endpoint and a loopback Node adapter around the Worker with disposable SQLite-backed D1 and a test bucket. It exercises signed calls, decisions, expiry and cancellation in each direction. It drops invitation replies, results, status requests and cancellations, switches off each home in turn, and runs public, session and message flow checks on both homes. It does not simulate deployed Durable Objects, live D1/R2, WebRTC media or physical devices.

The separate browser regression runs Chrome and Edge against a disposable Phoenix server and a local Miniflare Worker. It checks Busy and 15-second timeouts in both directions, denied microphone access and retry, microphone release, offline sending from Central, and playback matching the caller's audio hash. See `conformance/README.md` in the veejrcentral checkout for the three-terminal setup.

## Pausing and resuming a rollout

1. Save both release identifiers and the current flag settings. Unset `VEEJR_ANSWERING_MACHINE` on the affected home and restart or redeploy the **current** release. Check both discovery endpoints again. Verify a fresh call uses legacy signalling and the caller sees no recording offer.
2. Keep the current handlers and scheduled work available for pending decisions, signed cancellations, status and result retries. A late answer must leave a pending cancellation in place until the signed cancellation response arrives. Confirm that existing calls have ended and retries have cleared before switching versions. For an isolated pair the following read-only query should return zero. In a shared deployment account separately for ordinary live calls and pause new traffic before switching code.

   ```sql
   SELECT count(*) FROM calls
   WHERE ring_mode IS NOT NULL
     AND (state IN ('ringing', 'accepted') OR sync_at IS NOT NULL);
   ```

3. If reverting code, keep the additive schema, signing keys, databases and attachment stores. Never run a down migration for this procedure. Check an existing message from both accounts, then Busy, live answer and hangup in both directions. Recheck discovery before re-enabling one test pair. Stop on duplicate delivery, a stale ring, a prompt after answer or cancellation, or lost playback.

For the isolated upgrade and rollback rehearsal see `conformance/answering-machine-rollback.mjs` in Central and `scripts/answering_machine_rollback.exs` in Phoenix. The detailed commands, baseline revisions and limits are in `docs/ANSWERING_MACHINE_VERIFICATION.md` in Phoenix.

## Release checklist

See the [final staging results](ANSWERING_MACHINE_VERIFICATION.md#final-cloudflare-staging-round) for measured outcomes and remaining checks.

Phoenix 0.4.48 supports the answering machine when the service environment sets `VEEJR_ANSWERING_MACHINE=1`. Central 0.4.0 enables it in the production Worker configuration. To pause Central, remove the flag from the deployed configuration and redeploy. Continue device testing for denied permission, disappearing tabs, key changes, reconnects and older clients. Verify missed alarms and account changes on a staging Worker. Review lingering mirrors and callback retry behavior under long outages. The recorder currently needs IndexedDB and Web Locks to send. The 1.1 personal greeting and 1.2 inbox are available on the development branches. Native Android voicemail recording remains planned.

The [draft contract](ANSWERING_MACHINE_SPEC.md) and [implementation backlog](ANSWERING_MACHINE_PLAN.md) describe the target. This page describes the implemented subset. The crypto smoke test runs separately with Node 24 via `node --experimental-strip-types scripts/verify-voicemail-interop.mjs . ../veejrcentral`.
