import Foundation

func phoneInboxTest() {
    let items = PhoneInbox.parse(inbox([item("a"), item("x", kind: "done"), item("y", run: "a/b"), item("b", run: "run-2")]))
    expect(items?.map(\.id) == ["a", "b"], "known kinds with plain ids only")
    expect(PhoneInbox.parse(inbox((1...25).map { item("i\($0)") }))?.count == 20, "never more than 20")
    expect(PhoneInbox.parse("<html>") == nil, "a broken body is nil")
    expect(PhoneInbox.parse(inbox([])) == [], "an empty inbox")
    expect(PhoneInbox.notificationId(cezarId: cezarA, itemId: "r:review:t") == "cezar.inbox.\(cezarA).r:review:t", "one id per item")
    expect(PhoneInbox.notificationId(cezarId: cezarA, itemId: "x") == WatchMessage.notificationId(cezarId: cezarA, itemId: "x"), "the watch uses the same id")
    // A reply from a polled notification keeps one key across retries.
    let id = PhoneInbox.notificationId(cezarId: cezarA, itemId: "r:review:t")
    expect(ReplySender.idempotencyKey(id) == ReplySender.idempotencyKey(id), "stable reply key")
}

func inboxFetchTest() {
    let link = FakeLink()
    link.answers = [ok([item("a")])]
    let items = InboxFetch(userAgent: "CezarMobile/1 (ios)").fetch(link)
    expect(items?.count == 1, "items read")
    expect(link.paths == ["GET /api/v1/workspace/phone/inbox"], "one GET of inbox")
    expect(link.readyWait == 20000, "20 s budget by default")
    expect(link.closed == 1, "closed")

    let short = FakeLink()
    short.answers = [ok([])]
    _ = InboxFetch(userAgent: "u").fetch(short, budgetMs: 5000)
    expect(short.readyWait == 5000, "a smaller round budget wins")

    let down = FakeLink()
    down.up = false
    expect(InboxFetch(userAgent: "u").fetch(down) == nil && down.paths.isEmpty && down.closed == 1, "no session: nil, closed")
    let error = FakeLink()
    error.answers = [ReplyAnswer(status: 409, body: "{\"error\":\"push is off\"}")]
    expect(InboxFetch(userAgent: "u").fetch(error) == nil, "an error status is nil")
    let spent = FakeLink()
    expect(InboxFetch(userAgent: "u").fetch(spent, budgetMs: 0) == nil && spent.closed == 1, "no budget: nil, still closed")
}

func inboxShownTest() {
    let directory = temporaryDirectory()
    let shown = InboxShown(directory: directory)
    expect(!shown.knows(cezarA), "unknown before the first poll")
    expect(shown.take(key: cezarA, ids: ["a", "b"]) == [], "the first poll is a baseline")
    expect(shown.knows(cezarA), "known after")
    expect(shown.take(key: cezarA, ids: ["c", "a", "b"]) == ["c"], "only the new one")
    expect(shown.take(key: cezarA, ids: ["c", "a", "b"]) == [], "once")
    // b drops out (answered), then a new transition of it is a new id.
    expect(shown.take(key: cezarA, ids: ["c", "a"]) == [], "a shrink notifies nothing")
    expect(shown.take(key: cezarA, ids: ["b2", "c", "a"]) == ["b2"], "a new transition notifies")
    expect(shown.take(key: cezarB, ids: ["z"]) == [], "per key")
    expect(shown.take(key: cezarA, ids: ["n1", "n2", "n3", "c"], limit: 2) == ["n1", "n2"], "capped, newest first")
    expect(shown.take(key: cezarA, ids: ["n1", "n2", "n3", "c"]) == [], "the capped rest are marked shown")
    expect(InboxShown(directory: directory).take(key: cezarB, ids: ["z", "y"]) == ["y"], "survives a restart")
    shown.forget(key: cezarB)
    expect(!shown.knows(cezarB), "forgotten")
}

func inboxPollerTest() {
    let directory = temporaryDirectory()
    var links: [String: FakeLink] = [:]
    var posted: [[InboxPoller.Notice]] = []
    let servers = [relayServer("r1", cezarA, label: "Laptop"), ServerRecord(id: "d", label: "Direct", url: "https://cezar.example.test"),
                   relayServer("r2", cezarB, label: "Studio")]
    let poller = InboxPoller(servers: { servers }, link: { links[$0.id] }, fetch: InboxFetch(userAgent: "u"),
                             shown: InboxShown(directory: directory)) { posted.append($0) }

    // First round: a baseline, nothing posted; the second cezar has no link.
    links["r1"] = FakeLink()
    links["r1"]!.answers = [ok([item("old")])]
    let first = poller.poll(notify: true)
    expect(first == [InboxPoller.Inbox(cezarId: cezarA, label: "Laptop", items: PhoneInbox.parse(inbox([item("old")]))),
                     InboxPoller.Inbox(cezarId: cezarB, label: "Studio", items: nil)], "relay cezars only, unreadable is nil")
    expect(posted.isEmpty, "the first round posts nothing")

    // Second round: one new item becomes one notification with the reply content.
    links["r1"] = FakeLink()
    links["r1"]!.answers = [ok([item("new", run: "run-9", title: "Deploy"), item("old")])]
    links["r2"] = FakeLink()
    links["r2"]!.answers = [ok([])]
    _ = poller.poll(notify: true)
    expect(posted.count == 1 && posted.first?.count == 1, "one notice")
    let notice = posted.first?.first
    expect(notice?.id == "cezar.inbox.\(cezarA).new", "the item's own id")
    expect(notice?.content.title == "Animations · Deploy", "workspace · title")
    expect(notice?.content.userInfo == ["s": cezarA, "p": "animations", "r": "run-9", "id": "new"], "Reply's userInfo")
    let request = ReplyDelivery.Request(userInfo: notice!.content.userInfo, text: "go on", requestId: notice!.id)
    expect(request.cezarId == cezarA && request.runId == "run-9", "ReplyDelivery reads it as a push's")

    // Reading for the watch in a build with pushes: no notices, nothing marked.
    links["r1"] = FakeLink()
    links["r1"]!.answers = [ok([item("newer"), item("new", run: "run-9"), item("old")])]
    links["r2"] = FakeLink()
    links["r2"]!.answers = [ok([])]
    let read = poller.poll(notify: false)
    expect(posted.count == 1, "notify off posts nothing")
    expect(read.first?.items?.count == 3, "but reads")
    links["r1"] = FakeLink()
    links["r1"]!.answers = [ok([item("newer"), item("new", run: "run-9"), item("old")])]
    links["r2"] = FakeLink()
    links["r2"]!.answers = [ok([])]
    _ = poller.poll(notify: true)
    expect(posted.last?.map(\.id) == ["cezar.inbox.\(cezarA).newer"], "still new once notifying")

    // A spent round budget skips the rest.
    var now: Int64 = 0
    let timed = InboxPoller(servers: { servers }, link: { links[$0.id] }, fetch: InboxFetch(userAgent: "u", clock: { now }),
                            shown: InboxShown(directory: temporaryDirectory()), clock: { now }) { _ in }
    let slow = FakeLink()
    slow.answers = [ok([])]
    links["r1"] = slow
    links["r2"] = FakeLink()
    now = 0
    let skipped = timed.poll(notify: true, budgetMs: 0)
    expect(skipped.allSatisfy { $0.items == nil } && slow.paths.isEmpty, "no budget, no link opened")
}
