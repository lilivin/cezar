import Foundation

private func watchItem(_ id: String, at: String = "2026-12-25T10:00:00.000Z", summary: String = "Rendered 10 loops.") -> WatchMessage.Item {
    WatchMessage.Item(cezarId: cezarA, computer: "Laptop", id: id, kind: "review", projectId: "animations", runId: "run-1",
                      workspace: "Animations", title: "Ten intro loops", summary: summary, at: at)
}

private func json(_ message: [String: Any]) -> String { message[WatchMessage.key] as? String ?? "" }

func watchMessageTest() {
    let ask = WatchMessage.encode(.inbox)
    expect(json(ask).contains("\"v\":1") && json(ask).contains("\"type\":\"inbox\""), "versioned inbox request")
    expect((try? WatchMessage.request(ask).get()) == .inbox, "round trip inbox")
    let reply = WatchMessage.Reply(cezarId: cezarA, projectId: "animations", runId: "run-1", text: "Ship it", idempotencyKey: "k")
    expect((try? WatchMessage.request(WatchMessage.encode(.reply(reply))).get()) == .reply(reply), "round trip reply")
    expect(WatchMessage.answer(WatchMessage.encode(.inbox([watchItem("a")]))) == .inbox([watchItem("a")]), "inbox answer")
    expect(WatchMessage.answer(WatchMessage.encode(.reply(.held))) == .reply(.held), "reply answer")
    expect(WatchMessage.answer(WatchMessage.encode(.refused("nope"))) == .refused("nope"), "refusal")
    // Versions and junk.
    let future = [WatchMessage.key: "{\"v\":2,\"type\":\"inbox\"}"]
    if case .failure(let refusal) = WatchMessage.request(future) { expect(refusal.reason.contains("version 2"), "a newer version is refused") } else { expect(false, "v2 refused") }
    if case .failure = WatchMessage.request(["json": "{\"v\":1,\"type\":\"merge\"}"]) { expect(true, "") } else { expect(false, "unknown type refused") }
    if case .failure = WatchMessage.request(["json": "{\"v\":1,\"type\":\"reply\"}"]) { expect(true, "") } else { expect(false, "reply without body refused") }
    if case .failure = WatchMessage.request(["other": 1]) { expect(true, "") } else { expect(false, "no json refused") }
    expect(WatchMessage.answer(["json": "{\"v\":2,\"type\":\"inbox\",\"items\":[]}"]) == .refused("version 2 is not supported"), "a newer answer is a refusal")
    expect(WatchMessage.answer(["json": "garbage"]) == nil, "unreadable answer")
}

func watchBridgeTest() {
    let directory = temporaryDirectory()
    let drafts = ReplyDrafts(directory: directory)
    let server = relayServer("r1", cezarA, label: "Laptop")
    var link: FakeLink?
    var held = false
    let delivery = ReplyDelivery(drafts: drafts, sender: ReplySender(userAgent: "u"), servers: { [server] }, link: { _ in link })
    let parsed = PhoneInbox.parse(inbox([item("old", at: "2026-12-25T09:00:00.000Z"), item("b", run: "run-2", at: "2026-12-25T11:00:00.000Z")]))
    let bridge = WatchBridge(inbox: {
        [InboxPoller.Inbox(cezarId: cezarA, label: "Laptop", items: parsed),
         InboxPoller.Inbox(cezarId: cezarB, label: "Studio", items: PhoneInbox.parse(inbox([item("c", at: "2026-12-25T10:00:00.000Z")]))),
         InboxPoller.Inbox(cezarId: "cezarcezarcezarcezar03", label: "Off", items: nil)]
    }, delivery: delivery, held: { held })

    // inbox: newest first across computers, each with its computer.
    if case .inbox(let items)? = WatchMessage.answer(bridge.answer(WatchMessage.encode(.inbox))) {
        expect(items.map(\.id) == ["b", "c", "old"], "newest first across computers")
        expect(items.first?.computer == "Laptop" && items[1].cezarId == cezarB, "computer and cezar carried")
    } else {
        expect(false, "inbox answered")
    }

    // reply: messages first, sent.
    let reply = WatchMessage.Reply(cezarId: cezarA, projectId: "animations", runId: "run-1", text: "Ship it",
                                   idempotencyKey: "6f1c2d4e-8a9b-4c3d-9e2f-1a2b3c4d5e6f")
    link = FakeLink()
    link!.answers = [ReplyAnswer(status: 200, body: "{}")]
    expect(WatchMessage.answer(bridge.answer(WatchMessage.encode(.reply(reply)))) == .reply(.sent), "sent")
    expect(link!.paths == ["POST /api/v1/p/animations/runs/run-1/messages"], "through ReplySender")
    expect(link!.bodies.first?.contains("\"idempotencyKey\":\"6f1c2d4e-8a9b-4c3d-9e2f-1a2b3c4d5e6f\"") == true, "the watch's key is kept")

    // reply: no link: a draft on the iPhone.
    link = nil
    expect(WatchMessage.answer(bridge.answer(WatchMessage.encode(.reply(reply)))) == .reply(.notSent), "not sent")
    expect(drafts.all().count == 1, "kept as a draft on the iPhone")

    // reply: the app lock holds it.
    held = true
    expect(WatchMessage.answer(bridge.answer(WatchMessage.encode(.reply(reply)))) == .reply(.held), "held by the lock")
    held = false

    // reply: an unknown computer.
    let stranger = WatchMessage.Reply(cezarId: cezarB, projectId: "p", runId: "r", text: "x", idempotencyKey: "k")
    expect(WatchMessage.answer(bridge.answer(WatchMessage.encode(.reply(stranger)))) == .reply(.ignored), "ignored")

    // A version it does not speak.
    expect(WatchMessage.answer(bridge.answer([WatchMessage.key: "{\"v\":9,\"type\":\"inbox\"}"])) == .refused("version 9 is not supported"), "refused")
}

func watchDraftsTest() {
    let directory = temporaryDirectory()
    let drafts = WatchDrafts(directory: directory)
    let first = WatchMessage.Reply(cezarId: cezarA, projectId: "p", runId: "r", text: "one", idempotencyKey: "k1")
    let second = WatchMessage.Reply(cezarId: cezarA, projectId: "p", runId: "r", text: "two", idempotencyKey: "k2")
    let other = WatchMessage.Reply(cezarId: cezarA, projectId: "p", runId: "r2", text: "x", idempotencyKey: "k3")
    drafts.keep(first)
    drafts.keep(other)
    drafts.keep(second)
    expect(drafts.all().map(\.idempotencyKey) == ["k3", "k2"], "a newer reply to the same task replaces the older")
    expect(drafts.draft(cezarId: cezarA, projectId: "p", runId: "r")?.text == "two", "found per task")
    drafts.drop(first)
    expect(drafts.all().count == 2, "dropping a replaced key leaves the newer")
    drafts.drop(second)
    expect(WatchDrafts(directory: directory).all().map(\.idempotencyKey) == ["k3"], "persisted")
    drafts.drop(other)
    expect(drafts.all().isEmpty, "empty")
}

func watchTextTest() {
    expect(WatchText.spoken(watchItem("a")) == "Animations. Ten intro loops. Rendered 10 loops.", "workspace, title, summary")
    expect(WatchText.spoken(watchItem("a", summary: " ")) == "Animations. Ten intro loops. Ready for review.", "kind words when no summary")
    let now = WatchText.parseIso("2026-12-25T12:00:00.000Z")!
    expect(WatchText.age("2026-12-25T11:59:30.000Z", now: now) == "now", "now")
    expect(WatchText.age("2026-12-25T11:55:00.000Z", now: now) == "5m", "minutes")
    expect(WatchText.age("2026-12-25T09:00:00Z", now: now) == "3h", "hours, no fraction")
    expect(WatchText.age("2026-12-23T12:00:00.000Z", now: now) == "2d", "days")
    expect(WatchText.age("yesterday", now: now) == "", "unreadable")
    expect(WatchText.outcomeWords(.unreachable).contains("draft"), "unreachable keeps a draft")
    expect(WatchCountStore.decode(WatchCountStore.encode(7)) == 7, "count round trip")
    expect(WatchCountStore.decode(WatchCountStore.encode(-3)) == 0, "never negative")
    expect(WatchCountStore.decode(Data("x".utf8)) == nil, "junk")
}

func watchIgnoredTest() {
    let directory = temporaryDirectory()
    let ignored = WatchIgnored(directory: directory)
    expect(ignored.visible(["a", "b", "c"]) == ["a", "b", "c"], "nothing ignored at first")
    ignored.ignore("b")
    expect(ignored.contains("b") && !ignored.contains("a"), "ignores one id")
    expect(ignored.visible(["a", "b", "c"]) == ["a", "c"], "hidden, order kept")
    expect(WatchIgnored(directory: directory).visible(["b", "b2"]) == ["b2"], "survives a restart; a new transition shows")
    ignored.ignore("b")
    for index in 0..<WatchIgnored.limit { ignored.ignore("x\(index)") }
    expect(!ignored.contains("b"), "the oldest falls away past the limit")
    expect(ignored.contains("x\(WatchIgnored.limit - 1)"), "the newest stays")
}
