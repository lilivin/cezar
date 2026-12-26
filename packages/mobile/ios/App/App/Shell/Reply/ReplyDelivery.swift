import Foundation

/// What happens to a reply from a notification's Reply action, apart from the notification itself
/// (spec 2026-12-25-phone-reply-from-notification § 3). Plain, so it runs on macOS; `Push/ReplyHandler`
/// adds the background task and the notifications.
final class ReplyDelivery {
    enum Outcome: Equatable {
        case sent
        /// The run was deleted: its draft goes too.
        case gone
        /// Kept as a draft: no link in time, an error status, or iOS ended the background task.
        case notSent
        /// Kept as a draft: the app lock had engaged, so nothing was sent.
        case held
        /// Nothing to send: empty text, ids that are not plain, or a cezar this phone no longer has.
        case ignored
    }

    /// What a Reply action carries: the notification's `userInfo`, its text and its request id.
    struct Request: Equatable {
        let cezarId: String?
        let projectId: String?
        let runId: String?
        let text: String
        let requestId: String

        init(userInfo: [AnyHashable: Any], text: String, requestId: String) {
            cezarId = userInfo[PhoneLatest.keyCezar] as? String
            projectId = userInfo[PhoneLatest.keyProject] as? String
            runId = userInfo[PhoneLatest.keyRun] as? String
            self.text = text
            self.requestId = requestId
        }
    }

    private let drafts: ReplyDrafts
    private let sender: ReplySender
    private let servers: () -> [ServerRecord]
    private let link: (ServerRecord) -> ReplyLink?

    init(drafts: ReplyDrafts, sender: ReplySender, servers: @escaping () -> [ServerRecord], link: @escaping (ServerRecord) -> ReplyLink?) {
        self.drafts = drafts
        self.sender = sender
        self.servers = servers
        self.link = link
    }

    /// The draft this request would keep, or nil when there is nothing to send.
    func draft(_ request: Request) -> ReplyDraft? {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, PushIds.validCezarId(request.cezarId), let cezarId = request.cezarId,
              let projectId = request.projectId, let runId = request.runId,
              PhoneLatest.validId(projectId), PhoneLatest.validId(runId),
              servers().contains(where: { $0.relay?.cezarId == cezarId }) else { return nil }
        return ReplyDraft(cezarId: cezarId, projectId: projectId, runId: runId, text: text, key: ReplySender.idempotencyKey(request.requestId))
    }

    /// Blocks up to the sender's budget: never on the main thread. `held`: the app lock engaged past its window.
    func deliver(_ request: Request, held: Bool) -> Outcome {
        guard let draft = draft(request), let server = servers().first(where: { $0.relay?.cezarId == draft.cezarId }) else { return .ignored }
        if held {
            drafts.keep(draft)
            return .held
        }
        guard let link = link(server) else {
            drafts.keep(draft)
            return .notSent
        }
        switch sender.send(draft, over: link) {
        case .sent:
            drafts.drop(draft)
            return .sent
        case .gone:
            drafts.drop(draft)
            return .gone
        case .notSent:
            drafts.keep(draft)
            return .notSent
        }
    }

    /// iOS ended the background task first: the text is kept, whatever the request still does.
    func expired(_ request: Request) {
        if let draft = draft(request) { drafts.keep(draft) }
    }
}
