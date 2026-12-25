# Reply to a task from its phone notification (and the watch)

Status: draft 2026-12-25. Stage 1 of the iPhone + Apple Watch voice loop. Builds on
`2026-11-01-relay-qr-pairing.md` (R5 push), `2026-11-20-phone-notifications-inbox.md` and
`RELAY_PROTOCOL.md` § 7.

## Goal

A task settles. The phone (and, mirrored, the watch) shows **which workspace, which task, and one
line of what happened**. The user taps **Reply**, dictates on the watch or types on the phone, and
the task continues. They never open the cockpit.

```
cezar ──sealed summary──▶ relay ──APNs──▶ NSE decrypts ──▶ "Animations · Ten intro loops"
                                                            "Rendered 10 loops, waiting for review."
                                                            [Reply] [Open]
watch/phone dictation ──▶ app (background) ──relay session──▶ /runs/:id/messages or /continue ──▶ task continues
```

## Owner decisions (2026-12-25)

| Question | Decision |
| --- | --- |
| May task text ride in a push? | **Yes**, sealed end to end to the phone, so the relay and Apple carry only ciphertext. |
| May a notification act on a task? | **Yes**, a reply that continues the task. This lifts "nothing is ever approved from a notification" (`packages/mobile/README.md`) for replies only: approvals, merges and review publishing stay in the app. |
| Distribution | The owner's own devices only: TestFlight/development signing. Not a store feature yet. |

## What changes

### 1. Sealed content (cezar)

- A push signal gains an optional subject `{ projectId, runId }` for the kinds `task`, `review`,
  `failed` and `question`. `RelayService.signalPush` and the sink's `signal` carry it, and the manager
  path keeps sending none.
- At send time cezar builds the plaintext, at most 1,024 bytes of UTF-8 JSON:
  `{ "v": 1, "k": kind, "p": projectId, "r": runId, "w": workspace name, "t": task title ≤ 80, "s": summary ≤ 240 }`.
  The summary is the run's final agent message with markdown, code fences and `CEZ:*` markers stripped,
  cut at a sentence boundary. No model call in Stage 1.
- It is sealed with **HPKE base mode** (RFC 9180: DHKEM(X25519, HKDF-SHA256), HKDF-SHA256,
  ChaCha20-Poly1305, `info` = `"cezar-push-v1" ‖ cezarId`) to the phone's **seal key**. That suite is
  CryptoKit's `HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly` (iOS 17+). On Node, build it from
  `node:crypto` (`diffieHellman`, `hkdf`, `chacha20-poly1305`), tested against RFC 9180 § A.2 vectors.
  The result goes into `sealed` as `enc ‖ ciphertext`, base64url.
- The seal key is a separate X25519 key the phone generates for this purpose, never the Noise static
  key (`noiseKey`), so one key never serves two protocols. The phone sends it on
  `PUT /api/v1/workspace/phone/push/prefs` as `sealKey` (b64u43), with `"sealed"` added to
  `understands`. It is stored on the device row in `devices.json`. Every new field is optional, and the
  contract schema in `packages/contract` comes first.
- A phone that does not declare `sealed` gets today's push, unchanged.

### 2. Relay (`open-mercato/rome`, separate task)

- `POST /v1/push` with `kind: "attention"` accepts an optional `sealed` (base64url, ≤ 2,048 chars).
  The relay forwards it verbatim, never parses it, and adds it to its key allowlist.
- **APNs**: top-level `"e": "<sealed>"` beside `s`. When `e` is present, omit `apns-collapse-id`, so two
  tasks are two notifications. Grouping comes from `thread-id` = `cezarId`, set by the relay.
- **FCM**: `data.e`. Android is out of scope for Stage 1, but the field costs nothing.
- An older relay answers 400. cezar then re-sends that one push without `sealed` and stops sealing
  until it restarts, the same fallback `count` uses.
- `RELAY_PROTOCOL.md` § 7 gets the field. What it exposes is size and timing, not content.

### 3. iPhone app (`packages/mobile/ios`)

- **Seal key**: generated on the first notifications switch-on, kept in a Keychain access group
  shared with the Notification Service Extension (an app-group entitlement on both targets), this
  device only, never synced.
- **NSE** (`NotificationService.swift`): when `e` is present it opens the seal. Then:
  - title becomes `<workspace> · <task title>`, body becomes the summary;
  - `categoryIdentifier` becomes `cezar.reply` when `r` is present;
  - `p`, `r` and `s` go into `userInfo`.

  Any failure (no key, bad seal, out of time) falls back to today's naming. The NSE never touches the
  network.
- **Category** `cezar.reply`, registered at launch:
  - `Reply`: a `UNTextInputNotificationAction` with `.authenticationRequired` and without
    `.foreground`. A locked iPhone asks for Face ID first; an unlocked watch on the wrist counts.
  - `Open`: `.foreground`. It opens that server at `/p/<projectId>/runs/<runId>`.
  - The watch shows both actions with no watch app, and Reply on the watch is dictation.
- **Delivery**: `userNotificationCenter(_:didReceive:)` gets the text and starts a background task.
  It opens the relay link to `s` through `RelayConnections` and sends
  the reply as § 4 describes, with `{ text, idempotencyKey: <notification request id> }`.
  - The idempotency key makes a retry safe, because `message-receipts.ts` answers a repeat with the
    first result.
  - On success the delivered notification is replaced by a quiet "Sent".
  - On failure (no link within 20 s, a 4xx or 5xx, or iOS expiring the task) the text is kept as a
    draft for that run, and a local notification says the reply was not sent and offers a tap to open
    it. Opening the run fills in the draft.
- **App lock**: Reply respects it. If the lock is on and the app has been locked longer than its
  window, the reply is held as a draft and the app asks to unlock, instead of sending.

### 4. Server side of the reply

No new route. The phone tries `/runs/:id/messages` first: it delivers to a live or parked session
and stacks onto a queued run. A settled run answers `409 session closed`, and the phone then sends the
same text and key to `/runs/:id/continue`, which reopens the session with it (spec 003), as the
cockpit does. Both routes take `idempotencyKey`. `askRequestId` is never sent, so the review-chat
refusal (`refusesTaskReviewReply`) does not apply. A deleted run answers 404, which the phone shows
as "Task no longer exists".

## Explicitly not in Stage 1

- **Reading aloud and a watch app.** That is Stage 2: a SwiftUI watchOS target with **Read**
  (`AVSpeechSynthesizer`, Polish voice), **Reply** (dictation, a transcript and a Send confirmation)
  and a complication for the count. Stage 2 also adds a short "spoken summary", one cheap model call
  per settled task, behind a per-phone switch.
- Android, AirPods/Siri announce, approvals or merges from a notification, several runs in one push.

## Risks and checks

| Risk | Check |
| --- | --- |
| Dictated text-input replies from the watch reportedly not reaching third-party apps (one community report) | First thing to verify on hardware, before the rest. If true, Stage 2's watch app becomes the reply path. |
| The 1-minute push floor (`PUSH_MIN_INTERVAL_MS`) folds two finishes into one push | The push names the newest run and adds "+N more", and Reply targets only the named run. |
| A misheard dictation continues a task | Watch dictation already shows the transcript before Send. The message is ordinary task input, so it is visible in the task and can be corrected. |
| Background time | iOS gives ~30 s. The link opens within it on Wi-Fi or LTE, and failure keeps a draft. |
| Push payload limit (4 KB) | 1,024 B of plaintext seals to under 1,500 base64url chars. |

## Tests

- cezar: HPKE vectors (RFC 9180 § A.2), a seal round trip, the `pushBody` key set with and without
  `sealed`, the 400 fallback, and the subject carried for each kind.
- iOS: the Swift unit tests (`npm run test:swift`) cover opening a seal against the same vectors,
  NSE fallback on a bad seal, the category for each kind, and draft keep and restore.
- Contract parity for `sealKey` and `understands: "sealed"`.
- Manual, on the owner's devices: a task settles, the watch buzzes, dictate a reply, the task resumes.
