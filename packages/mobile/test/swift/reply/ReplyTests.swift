import Foundation
import UserNotifications

func phoneLatestTest() {
    // oneItemNamesWorkspaceAndTask
    let one = PhoneLatest.parse(latest([item("run-1:review:1")]))
    expect(one?.count == 1, "one item parsed")
    let content = one.flatMap { PhoneLatest.content($0, cezarId: cezarId) }
    expect(content?.title == "Animations · Ten intro loops", "title is workspace · title")
    expect(content?.body == "Rendered 10 loops, waiting for review.", "body is the summary")
    expect(content?.userInfo == ["s": cezarId, "p": "animations", "r": "run-1", "id": "run-1:review:1"], "userInfo p/r/id/s")

    // severalItemsNameTheNewestAndCountTheRest
    let three = PhoneLatest.parse(latest([item("a", run: "run-3", title: "Newest"), item("b", run: "run-2"), item("c")]))!
    let many = PhoneLatest.content(three, cezarId: cezarId)
    expect(many?.title == "Animations · Newest", "the newest is named")
    expect(many?.body == "Rendered 10 loops, waiting for review. (+2 more)", "+N more")
    expect(many?.userInfo["r"] == "run-3", "Reply targets the named run only")

    // anEmptySummaryHasWordsOfItsKind
    let failed = PhoneLatest.content(PhoneLatest.parse(latest([item("f", kind: "failed", summary: "")]))!, cezarId: cezarId)
    expect(failed?.body == "Failed", "failed with no summary")
    let asked = PhoneLatest.content(PhoneLatest.parse(latest([item("q", kind: "question", summary: "")]))!, cezarId: cezarId)
    expect(asked?.body == "Has a question for you", "question with no summary")

    // emptyOrBrokenKeepsTodaysNaming
    expect(PhoneLatest.parse(latest([])) == [], "empty list parses")
    expect(PhoneLatest.content([], cezarId: cezarId) == nil, "an empty list gives no content")
    expect(PhoneLatest.parse("<html>") == nil, "a broken body is nil")
    expect(PhoneLatest.parse("{\"items\":[{\"id\":1}]}") == nil, "a malformed item fails the parse")

    // unknownKindsAndUnsafeIdsAreDropped
    let mixed = PhoneLatest.parse(latest([item("x", kind: "done"), item("y", project: "../etc"), item("z", run: "a/b"), item("ok")]))
    expect(mixed?.map(\.id) == ["ok"], "only a known kind with plain ids")
    let six = PhoneLatest.parse(latest((1...6).map { item("i\($0)") }))
    expect(six?.count == 5, "never more than 5")

    // textIsOneLineAndCut
    let long = PhoneLatest.content(PhoneLatest.parse(latest([item("l", title: String(repeating: "t", count: 100), summary: "a\\nb\\tc")]))!, cezarId: cezarId)
    expect(long?.body == "a b c", "control characters flattened")
    expect(long.map { $0.title.count == "Animations · ".count + 80 && $0.title.hasSuffix("…") } ?? false, "title cut at 80")

    // taskPath
    expect(PhoneLatest.taskPath(projectId: "animations", runId: "4f4908b1-9f9e") == "/p/animations/tasks/4f4908b1-9f9e", "task path")
    for bad in ["", ".", "..", "a/b", "a?b", "a b", "%2e", "é"] {
        expect(PhoneLatest.taskPath(projectId: bad, runId: "r") == nil, "refuses project \(bad)")
        expect(PhoneLatest.taskPath(projectId: "p", runId: bad) == nil, "refuses run \(bad)")
    }
    expect(PhoneLatest.taskPath(projectId: nil, runId: "r") == nil, "missing project")
}

func latestFetchTest() {
    // itemsInOneSessionAndTheLinkClosed
    let link = FakeLink()
    link.answers = [ReplyAnswer(status: 200, body: latest([item("a")]))]
    let items = LatestFetch(userAgent: "CezarMobile/1 (ios)").fetch(link)
    expect(items?.count == 1, "items read")
    expect(link.sent == [FakeLink.Sent(method: "GET", path: "/api/v1/workspace/phone/latest", body: "")], "one GET of latest")
    expect(link.readyWait == 20000, "20 s budget")
    expect(link.closed == 1, "closed")

    // anyFailureIsNilAndStillCloses
    for (up, answer) in [(false, ReplyAnswer(status: 200, body: latest([item("a")]))), (true, ReplyAnswer(status: 404, body: "")),
                         (true, ReplyAnswer(status: 409, body: "{}")), (true, ReplyAnswer(status: 200, body: "nope"))] as [(Bool, ReplyAnswer)] {
        let failing = FakeLink()
        failing.up = up
        failing.answers = [answer]
        expect(LatestFetch(userAgent: "x").fetch(failing) == nil, "fallback: up=\(up) status=\(answer.status)")
        expect(failing.closed == 1, "closed after a failure")
    }
    let silent = FakeLink()
    silent.answers = [nil]
    expect(LatestFetch(userAgent: "x").fetch(silent) == nil && silent.closed == 1, "no answer: fallback, closed")

    // aSpentBudgetSendsNothing
    var now: Int64 = 0
    let slow = SlowLink { now += 25000 }
    expect(LatestFetch(userAgent: "x", clock: { now }).fetch(slow) == nil && slow.sent == 0, "the budget went on the connect")
}

/// A session that comes up only after `wait` has spent the clock.
private final class SlowLink: ReplyLink {
    let wait: () -> Void
    var sent = 0
    init(_ wait: @escaping () -> Void) { self.wait = wait }
    func ready(timeoutMs: Int64) -> Bool { wait(); return true }
    func send(method: String, path: String, headers: [String: String], body: [UInt8]?, timeoutMs: Int64) throws -> ReplyAnswer {
        sent += 1
        return ReplyAnswer(status: 200, body: latest([]))
    }
    func close() {}
}

func replyCategoryTest() {
    let category = ReplyCategory.make()
    expect(category.identifier == "cezar.reply", "category id")
    expect(category.actions.map(\.identifier) == ["cezar.reply.send", "cezar.reply.open"], "Reply then Open")
    let reply = category.actions.first
    expect(reply is UNTextInputNotificationAction, "Reply takes text (dictation on the watch)")
    expect(reply.map { $0.options.contains(.authenticationRequired) && !$0.options.contains(.foreground) } ?? false,
           "Reply: authentication required, stays in the background")
    expect(category.actions.last.map { $0.options.contains(.foreground) } ?? false, "Open comes to the front")
    expect(ReplyCategory.all().map(\.identifier).sorted() == ["cezar.reply", "cezar.reply.notice"], "registered categories")
}

private let draft = ReplyDraft(cezarId: cezarId, projectId: "animations", runId: "run-1", text: "Make it 12 loops",
                               key: "5b1f0a52-3c44-4e8e-9d55-7c1b2b7b0d11")

func replySenderTest() {
    let sender = ReplySender(userAgent: "CezarMobile/1 (ios)")
    let body = "{\"idempotencyKey\":\"5b1f0a52-3c44-4e8e-9d55-7c1b2b7b0d11\",\"text\":\"Make it 12 loops\"}"

    // aLiveRunTakesTheMessage
    let live = FakeLink()
    live.answers = [ReplyAnswer(status: 200, body: "{\"delivered\":true}")]
    expect(sender.send(draft, over: live) == .sent, "delivered")
    expect(live.sent == [FakeLink.Sent(method: "POST", path: "/api/v1/p/animations/runs/run-1/messages", body: body)], "messages, text and key only")
    expect(live.closed == 1, "closed")

    // aClosedSessionContinuesWithTheSameTextAndKey
    let settled = FakeLink()
    settled.answers = [ReplyAnswer(status: 409, body: "{\"error\":\"session closed\"}"), ReplyAnswer(status: 200, body: "{}")]
    expect(sender.send(draft, over: settled) == .sent, "continued")
    expect(settled.sent.map(\.path) == ["/api/v1/p/animations/runs/run-1/messages", "/api/v1/p/animations/runs/run-1/continue"], "409 then /continue")
    expect(settled.sent.last?.body == body, "the same text and key")

    // anotherConflictIsNotAContinue
    let blocked = FakeLink()
    blocked.answers = [ReplyAnswer(status: 409, body: "{\"error\":\"provider signed out\"}")]
    expect(sender.send(draft, over: blocked) == .notSent && blocked.sent.count == 1, "only session closed continues")

    // aDeletedRunIsGone
    let deleted = FakeLink()
    deleted.answers = [ReplyAnswer(status: 404, body: "{\"error\":\"not found\"}")]
    expect(sender.send(draft, over: deleted) == .gone, "404 on messages")
    let deletedLater = FakeLink()
    deletedLater.answers = [ReplyAnswer(status: 409, body: "{\"error\":\"session closed\"}"), ReplyAnswer(status: 404, body: "{}")]
    expect(sender.send(draft, over: deletedLater) == .gone, "404 on continue")

    // failuresAreNotSent
    let down = FakeLink()
    down.up = false
    expect(sender.send(draft, over: down) == .notSent && down.sent.isEmpty && down.closed == 1, "no link in 20 s")
    for status in [400, 403, 500, 503] {
        let failing = FakeLink()
        failing.answers = [ReplyAnswer(status: status, body: "{}")]
        expect(sender.send(draft, over: failing) == .notSent, "\(status) is not sent")
    }
    let silent = FakeLink()
    silent.answers = [nil]
    expect(sender.send(draft, over: silent) == .notSent, "no answer")
    let continueFails = FakeLink()
    continueFails.answers = [ReplyAnswer(status: 409, body: "{\"error\":\"session closed\"}"), ReplyAnswer(status: 500, body: "")]
    expect(sender.send(draft, over: continueFails) == .notSent, "a failed continue")

    // anUnsafeIdSendsNothing
    let unsafe = FakeLink()
    let bad = ReplyDraft(cezarId: cezarId, projectId: "../x", runId: "run-1", text: "hi", key: draft.key)
    expect(sender.send(bad, over: unsafe) == .notSent && unsafe.sent.isEmpty, "unsafe ids")

    // theKeyIsAUuidAndStable
    let uuid = "5B1F0A52-3C44-4E8E-9D55-7C1B2B7B0D11"
    expect(ReplySender.idempotencyKey(uuid) == uuid.lowercased(), "a request UUID is the key")
    let derived = ReplySender.idempotencyKey("cezar.reply.unsent.run-1")
    expect(derived == ReplySender.idempotencyKey("cezar.reply.unsent.run-1"), "stable for one id")
    expect(derived != ReplySender.idempotencyKey("cezar.reply.unsent.run-2"), "another id, another key")
    expect(derived.range(of: "^[0-9a-f]{8}-[0-9a-f]{4}-5[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$", options: .regularExpression) != nil,
           "an RFC 4122 UUID: \(derived)")
}

func replyDraftsTest() {
    let directory = temporaryDirectory()
    let drafts = ReplyDrafts(directory: directory)
    expect(drafts.all().isEmpty, "none yet")
    drafts.keep(draft)
    let newer = ReplyDraft(cezarId: cezarId, projectId: "animations", runId: "run-1", text: "No, 14", key: "k2")
    drafts.keep(newer)
    let other = ReplyDraft(cezarId: "cezarcezarcezarcezar02", projectId: "p", runId: "run-9", text: "x", key: "k3")
    drafts.keep(other)
    expect(ReplyDrafts(directory: directory).all() == [newer, other], "one per run, the newest, and it survives a restart")

    // takeHandsOverOneCezarsAndForgetsThem
    expect(drafts.take(cezarId: cezarId) == [newer], "this cezar's")
    expect(drafts.take(cezarId: cezarId).isEmpty, "taken once")
    drafts.drop(other)
    expect(drafts.all().isEmpty, "dropped")

    // theScriptFillsOnlyAnEmptyComposerOnce
    let script = ReplyDrafts.restoreScript([draft])
    expect(script?.contains("\"cez-chat-draft:task:animations:run-1:composer\"") ?? false, "the cockpit's task draft key")
    expect(script?.contains("\"Make it 12 loops\"") ?? false, "the text, as JSON")
    expect(script?.contains("cez-reply-restored:5b1f0a52-3c44-4e8e-9d55-7c1b2b7b0d11") ?? false, "a once-marker per reply")
    expect(script?.contains("if(!localStorage.getItem(d[0]))") ?? false, "never over the cockpit's own draft")
    let hostile = ReplyDraft(cezarId: cezarId, projectId: "p", runId: "r", text: "\"]);alert(1);//</script>", key: "k")
    let escaped = ReplyDrafts.restoreScript([hostile]) ?? ""
    expect(escaped.contains("\\\"]);alert(1);\\/\\/<\\/script>") || escaped.contains("\\\"]);alert(1);//</script>"), "text stays inside a JSON string")
    expect(ReplyDrafts.restoreScript([]) == nil, "nothing to restore")
    expect(ReplyDrafts.restoreScript([ReplyDraft(cezarId: cezarId, projectId: "a/b", runId: "r", text: "x", key: "k")]) == nil, "unsafe ids")
}

func replyDeliveryTest() {
    var link = FakeLink()
    let directory = temporaryDirectory()
    let drafts = ReplyDrafts(directory: directory)
    var servers = [relayRecord]
    let delivery = ReplyDelivery(drafts: drafts, sender: ReplySender(userAgent: "x"), servers: { servers }, link: { _ in link })
    let info: [AnyHashable: Any] = ["s": cezarId, "p": "animations", "r": "run-1", "id": "run-1:review:1"]
    let requestId = "5B1F0A52-3C44-4E8E-9D55-7C1B2B7B0D11"
    let request = ReplyDelivery.Request(userInfo: info, text: "  Make it 12 loops \n", requestId: requestId)

    // sentLeavesNoDraft
    link.answers = [ReplyAnswer(status: 200, body: "{}")]
    expect(delivery.deliver(request, held: false) == .sent, "sent")
    expect(link.sent.first?.body.contains("\"text\":\"Make it 12 loops\"") ?? false, "trimmed text")
    expect(link.sent.first?.body.contains(requestId.lowercased()) ?? false, "the notification request id is the key")
    expect(drafts.all().isEmpty, "no draft after a send")

    // aFailureKeepsTheDraftForThatRun
    link = FakeLink()
    link.up = false
    expect(delivery.deliver(request, held: false) == .notSent, "not sent")
    expect(drafts.all().map(\.runId) == ["run-1"] && drafts.all().first?.text == "Make it 12 loops", "draft kept")

    // aLaterSendDropsIt
    link = FakeLink()
    link.answers = [ReplyAnswer(status: 202, body: "{}")]
    expect(delivery.deliver(request, held: false) == .sent && drafts.all().isEmpty, "a later send drops the draft")

    // heldByTheLockSendsNothing
    link = FakeLink()
    expect(delivery.deliver(request, held: true) == .held, "held")
    expect(link.sent.isEmpty && drafts.all().count == 1, "held: nothing sent, draft kept")

    // goneDropsTheDraft
    link = FakeLink()
    link.answers = [ReplyAnswer(status: 404, body: "{}")]
    expect(delivery.deliver(request, held: false) == .gone && drafts.all().isEmpty, "404: Task no longer exists, no draft")

    // expiryKeepsIt
    delivery.expired(request)
    expect(drafts.all().count == 1, "iOS ended the task: draft kept")
    _ = drafts.take(cezarId: cezarId)

    // nothingToSend
    expect(delivery.deliver(ReplyDelivery.Request(userInfo: info, text: "  ", requestId: requestId), held: false) == .ignored, "empty text")
    expect(delivery.deliver(ReplyDelivery.Request(userInfo: ["s": cezarId], text: "hi", requestId: requestId), held: false) == .ignored, "no run")
    expect(delivery.deliver(ReplyDelivery.Request(userInfo: ["s": "short", "p": "p", "r": "r"], text: "hi", requestId: requestId), held: false) == .ignored,
           "malformed cezar id")
    servers = []
    expect(delivery.deliver(request, held: false) == .ignored, "a forgotten cezar")
    expect(drafts.all().isEmpty, "ignored keeps nothing")
}

func deviceBookPeerTest() {
    var book = DeviceBook()
    book.sync([relayRecord, ServerRecord(id: "m", label: "Box", url: "https://box.example.com")])
    let peer = book.peer(cezarId: cezarId)
    expect(peer?.id == "r" && peer?.relay == relayFields.withPort(0), "the book carries what the link needs, port left out")
    expect(book.peer(cezarId: "cezarcezarcezarcezar02") == nil && book.peer(cezarId: nil) == nil, "unknown cezar")
    var rebound = book
    rebound.sync([relayRecord.withPort(5200), ServerRecord(id: "m", label: "Box", url: "https://box.example.com")])
    expect(rebound == book, "a new listener port does not rewrite the book")

    // anOldBookStillReads
    let old = "{\"entries\":{\"r\":{\"name\":\"Laptop\",\"cezarId\":\"\(cezarId)\",\"waiting\":2}}}"
    let decoded = try? JSONDecoder().decode(DeviceBook.self, from: Data(old.utf8))
    expect(decoded?.entries["r"]?.waiting == 2 && decoded?.peer(cezarId: cezarId) == nil, "a book from before relay fields: no link, today's naming")
}

func lockHoldsReplyTest() {
    let start: Int64 = 1_000_000
    let cold = LockPolicy()
    expect(cold.holdsReply(enabled: true, now: start), "a cold start has not unlocked")
    expect(!cold.holdsReply(enabled: false, now: start), "lock off never holds")
    let policy = LockPolicy()
    policy.passed()
    expect(!policy.holdsReply(enabled: true, now: start), "unlocked and in front")
    policy.left(now: start)
    expect(!policy.holdsReply(enabled: true, now: start + LockPolicy.timeoutMs - 1), "inside the window")
    expect(policy.holdsReply(enabled: true, now: start + LockPolicy.timeoutMs), "past the window")
    expect(policy.holdsReply(enabled: true, now: start - 5), "a clock that went back holds")
}
