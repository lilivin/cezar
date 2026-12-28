# Reply to a task from its phone notification (and the watch)

Status: draft 2026-12-25. Stage 1 of the iPhone + Apple Watch voice loop. Builds on
`2026-11-01-relay-qr-pairing.md` (R5 push), `2026-11-20-phone-notifications-inbox.md` and
`RELAY_PROTOCOL.md` § 7.

## Goal

A task settles. The phone (and, mirrored, the watch) shows **which workspace, which task, and one
line of what happened**. The user taps **Reply**, dictates on the watch or types on the phone, and
the task continues. They never open the cockpit.

```
task settles ─▶ cezar signal ─▶ relay push (unchanged: "Cezar needs you", s) ─▶ APNs
   NSE wakes ─▶ opens its own relay session to cezar `s` ─▶ GET /workspace/phone/latest
             ─▶ "Animations · Ten intro loops" / "Rendered 10 loops, waiting for review."  [Reply] [Open]
watch/phone dictation ─▶ app (background) ─▶ relay session ─▶ /runs/:id/messages or /continue ─▶ task continues
```

## Owner decisions (2026-12-25)

| Question | Decision |
| --- | --- |
| May task text reach the phone's notification? | **Yes.** It travels only inside the end-to-end encrypted relay session, so the relay and Apple never see it. |
| May a notification act on a task? | **Yes**, a reply that continues the task. This lifts "nothing is ever approved from a notification" (`packages/mobile/README.md`) for replies only: approvals, merges and review publishing stay in the app. |
| Distribution | The owner's own devices only: development or TestFlight signing. Not a store feature yet. |
| Relay device keys on a locked phone | **Accepted**: the shared keys become `AfterFirstUnlockThisDeviceOnly` (were `WhenUnlocked`), so the NSE can fetch while the phone is locked. Still this device only, never synced. |

## Why the extension fetches instead of the push carrying text

The relay (`open-mercato/rome`) is not ours to change, and § 7 forwards nothing but `s` and the count.
So the APNs payload stays exactly as it is, and the Notification Service Extension (NSE), which already
runs on every push (`mutable-content: 1`), opens a relay session itself and reads the text from cezar,
in its ~30 s budget. Nothing in `RELAY_PROTOCOL.md` changes. A later option, should rome ever take an
opaque `sealed` field (HPKE to a phone-held key), would skip the fetch. It is not needed now.

Consequence: the relay's collapse id is still `cezarId`, so a second push replaces the first on screen.
`latest` therefore returns a short list, and the notification names the newest and adds "+N more".

## What changes

### 1. cezar: a push for every settled task

Today a push is raised only by a manager (`managers/engine.ts`: an important message, or a newly
waiting task it watches). A plain task that finishes sends nothing. Add one source:

- When a **top-level** run (not a dispatched child) enters `review`, `failed` or `waiting` (a turn
  ended asking the user, `CEZ:ASK`, or a waiting park), cezar raises a phone signal with kind `review`,
  `failed` or `question`, plus a **subject** `{ projectId, runId }`. `done` and `cancelled` raise
  nothing: the user ended those themselves. Hook it where a run's status is persisted, so it fires once
  per transition, never on a restart replay.
- The signal path gets an optional subject end to end: `RelayService.signalPush(managerId | undefined,
  kind, subject?)`, the sink's `signal`, and the Stage 1 in-session stream, where `PhoneSignalEvent`
  gains an optional `subject`. The manager path keeps sending a manager id and no subject.
- The phone's prefs already gate pushes by kind (spec 2026-11-20). A kind the phone switched off
  raises no push. The existing debounce and the 1-minute floor stay, because `latest` lists every
  item, so nothing is lost.

### 2. cezar: `GET /api/v1/workspace/phone/latest`

It belongs to the `phonePushRoutes` family, chained beside `/workspace/phone/signals`. It is
reachable only inside a relay session for the proven device (`relayDeviceId()`, 403 otherwise), 409
under `CEZ_PUSH=0` and 404 for an unknown device.

Contract (`packages/contract/src/phones.ts`, zod first, type inferred):

```ts
phoneLatestItemSchema = z.object({
  id: z.string(),                 // stable per signal: `${runId}:${status}:${transition time}`
  kind: z.enum(['review', 'failed', 'question']),
  projectId: z.string(),
  runId: z.string(),
  workspace: z.string(),          // the project's display name
  title: z.string().max(80),      // run title, else the task's first line
  summary: z.string().max(240),   // see below; '' when there is nothing
  at: z.string(),                 // ISO time of the transition
})
phoneLatestResponseSchema = z.object({ items: z.array(phoneLatestItemSchema).max(5) })
```

- `items` holds the signals raised for this device in the last hour, newest first, at most 5, and
  only for runs that still exist and are still in that state. An item answered from the desktop drops
  out.
- The list is in memory (a per-device ring buffer): a cezar restart empties it, and the NSE then
  falls back to today's naming.
- **Summary**: the run's last agent message with code fences, markdown markup and `CEZ:*` marker lines
  stripped, whitespace collapsed, and cut at the last sentence end before 240 characters. For
  `question`, the open ask's question text when the run has one. No model call.
- List it in BACKWARD_COMPATIBILITY.md §2. Contract parity tests cover both directions.

### 3. iPhone app (`packages/mobile/ios`)

- **Shared keys**: the device key and the paired-server records the relay link needs move to a Keychain
  access group shared by the app and the NSE (`keychain-access-groups` on both targets, this device only,
  never synced). On first launch, migrate the existing items into the group, and never re-pair.
- **NSE** (`NotificationService.swift`): after today's naming, it compiles in the relay client classes
  (`Shell/Relay/`, added to the NSE target), opens a link to `s` and reads
  `GET /api/v1/workspace/phone/latest`, with a 20 s budget of its own. With at least one item:
  - title becomes `<workspace> · <title>`, body becomes the summary, plus " (+N more)" when there are
    several;
  - `categoryIdentifier` becomes `cezar.reply`, and `threadIdentifier` becomes `s`;
  - `p`, `r`, `id` and `s` go into `userInfo`.

  No items, no link, an error or `serviceExtensionTimeWillExpire` all deliver today's naming. Memory:
  the NSE limit is about 24 MB, so it opens one link and no webview, and closes the link before
  calling the handler.
- **Category** `cezar.reply`, registered at launch:
  - `Reply`: a `UNTextInputNotificationAction` with `.authenticationRequired` and without
    `.foreground`. A locked iPhone asks for Face ID first; an unlocked watch on the wrist counts.
  - `Open`: `.foreground`. It opens that server at `/p/<projectId>/tasks/<runId>`.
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
| NSE time and memory (~30 s, ~24 MB) | A 20 s fetch budget and one link, falling back to today's naming. Measure on the device. |
| The app and its NSE both opening a link for one device | A new phone socket for a `deviceId` closes the old one with 4409 (§ 3). In practice they rarely overlap: cezar sends a relay push only to a phone with **no** live session (Stage 1 covers a live one). The NSE treats 4409 as "stop", and the app's existing reconnect handles a link the NSE replaced. |

## Tests

- cezar: a settled top-level run raises exactly one signal with its subject, while a child, `done` or a
  replay raises none; `latest` filters, orders and caps; the summary is stripped; 403/404/409; and the
  `pushBody` key set is unchanged (the relay request does not grow).
- iOS: the Swift unit tests (`npm run test:swift`) cover mapping `latest` to content (one item and
  several), fallback on an error or an empty list, the category, the reply routing (409 then
  `/continue`), and draft keep and restore. `npm run typecheck:ios` covers the NSE target.
- Contract parity for `latest` and the `subject` on `PhoneSignalEvent`.
- Manual, on the owner's devices: a task settles, the watch buzzes, dictate a reply, the task resumes.

## Stage 1b: the owner's free personal build, with no push (decided 2026-12-26)

The owner will not pay for the Apple Developer Program. A free personal team cannot use Push
Notifications, an app it signs expires after 7 days (re-signed from Xcode or SideStore), and it
cannot use the bundle ID `com.openmercato.cezar.mobile`, which belongs to the Open Mercato team. So
the relay's APNs path, and with it the NSE, can never fire for this build. Stage 1b gets as close as
it can without push. Everything above stays as it is for the official app.

### Personal build configuration

- A `Personal` configuration (or an xcconfig override) reads `DEVELOPMENT_TEAM` and a bundle prefix
  from an **uncommitted** `ios/Personal.xcconfig`, for example `com.<owner>.cezar`. A committed
  `Personal.xcconfig.example` documents the keys.
- In that configuration, drop the `aps-environment` entitlement, and anything else a personal team
  refuses. Keep keychain sharing. The official configuration is unchanged.
- The app still pairs through the public relay, which does not care about the bundle ID.

### Polling instead of push (iPhone)

- `BGAppRefreshTask` (`UIBackgroundModes: fetch`), requested at about 15 minutes. iOS decides the real
  cadence. Each run opens one relay link per saved relay cezar and reads
  `GET /api/v1/workspace/phone/inbox`.
- For every item it has not shown yet, it posts a **local** notification with today's reply content and
  the `cezar.reply` category, so Reply, `ReplyDelivery`, drafts and the Apple Watch mirroring all work
  as in Stage 1. Shown ids are kept per cezar.
- The same poll runs on app foreground and when the watch asks (below).

### `GET /api/v1/workspace/phone/inbox` (cezar)

- Relay-scoped like `latest` (403/404/409 the same). It returns everything waiting on the user **now**,
  with no time window: every top-level run in `review`, `failed` or `waiting`, in the `phoneLatestItemSchema`
  shape, newest first, at most 20.
- It reuses `phone-latest.ts` for the title and summary. The contract goes in `packages/contract` first,
  with parity tests and the BACKWARD_COMPATIBILITY.md §2 inventory, chained beside `latest`.

### Apple Watch app (watchOS, SwiftUI, embedded in the iOS app)

- It talks to the iPhone app over `WatchConnectivity`. `sendMessage` wakes the iPhone app in the
  background, and the iPhone does the relay call. The watch holds no relay keys.
  - Messages: `inbox` → items, and `reply {projectId, runId, text, idempotencyKey}` → result.
  - The protocol is JSON with a version field.
- Screens:
  - **Inbox**: workspace, title and age.
  - **Item**: the summary, with **Read** (`AVSpeechSynthesizer`, the device language, Polish when the
    phone is Polish) and **Reply** (system dictation or Scribble, the transcript shown, then **Send**).
- A complication shows the waiting count.
- `WKApplicationRefreshBackgroundTask` asks the iPhone for the inbox about every 15–30 minutes (the
  system's budget), and posts a local watch notification for new items, with Reply.
- When the iPhone is unreachable, the watch says so and keeps a typed reply as a draft, to send on the
  next contact.

### What the owner must do (cannot be automated)

1. Install Xcode with the iOS and watchOS platforms. That is roughly 20+ GB, and the Mac has about
   23 GB free. The T7 is exFAT, so Xcode cannot live on it directly: an APFS disk image on the T7, with
   Xcode inside it, works.
2. Sign in with an Apple ID in Xcode (Settings → Accounts). This creates the free personal team.
3. Turn on Developer Mode on the iPhone and the watch, build the `Personal` configuration to the
   iPhone, and re-sign every 7 days (or set up SideStore).

### Honest limits

- A notification comes when iOS or watchOS grants a background run: typically 15–60 minutes, less often
  on low battery or for an app opened rarely.
- Opening the app or the watch app always refreshes at once.
- The free account also caps sideloaded apps at 3 per device and new App IDs at 10 per week.

## Stage 1c: instant alerts through Pushover (decided 2026-12-28)

The owner keeps the free personal build and buys Pushover (5 USD, one-off) for the instant buzz the free
team cannot get.

- `packages/cezar/src/push/pushover.ts` posts one alert per task transition, from the same watcher as
  § 1, with the `phoneLatestItem` text: the title `<workspace> · <title>` and the message `<kind label>: <summary>`.
- It is opt-in through `CEZ_PUSHOVER_TOKEN` and `CEZ_PUSHOVER_USER`, both 30-character keys. The text
  goes to Pushover's servers, which is the trade the owner accepted.
- `CEZ_PUSHOVER_LINK`, an `https:` cockpit origin such as the owner's Tailscale URL, adds a tap to
  `/p/<projectId>/tasks/<runId>`. `CEZ_PUSHOVER_DEVICE` targets one device.
- Brakes: one alert per item id, at most 30 an hour, a 4xx refusal stops it until restart, and a
  transient failure warns once. It never runs under `CEZ_PUSH=0` or `CEZ_DRY_RUN=1`.
- Pushover's watch app shows the alert, but it cannot reply. Reading aloud and replying happen in
  CezarWatch, which reads the inbox fresh when opened. The personal build's own polled notifications
  then duplicate Pushover's, so the owner may switch the app's notifications off in iOS Settings.

## Stage 1d: Read, Reply and Ignore on the watch (2026-12-28)

- The watch notification category `cezar.watch.item` has three actions:
  - **Read** opens the item and speaks the summary at once.
  - **Reply** opens dictation.
  - **Ignore** is destructive and runs in the background.

  The item screen has the same three.
- Ignore is local to the watch (`Shell/Watch/WatchIgnored.swift`). It hides that item id, which carries
  the transition time, so the task returns when it waits on the user again. It also removes the
  delivered notification and updates the count. Nothing reaches cezar: the task stays as it is in the
  cockpit.
- A Pushover alert cannot carry these actions, and a tap on it cannot open CezarWatch. After a Pushover
  buzz, the complication or the app opens the inbox fresh.
