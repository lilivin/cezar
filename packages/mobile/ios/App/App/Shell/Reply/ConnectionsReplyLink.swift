import Foundation

/// The app's link for a reply, through `RelayConnections`: the server on screen keeps its own, and a
/// link made for the reply goes again after it. App only: the extension opens an `OwnedReplyLink`.
final class ConnectionsReplyLink: ReplyLink {
    private let relay: RelayConnections
    private let serverId: String
    private let link: RelayLink
    private let http: TunnelHttp
    /// Whether the switcher already held this link, or the link was stopped, before the reply took it.
    private let hadWarm: Bool
    private let wasIdle: Bool

    init?(relay: RelayConnections, server: ServerRecord) {
        let hadWarm = relay.warming(server.id)
        guard let link = relay.warm(server) else { return nil }
        self.relay = relay
        serverId = server.id
        self.link = link
        self.hadWarm = hadWarm
        wasIdle = link.status().kind == .idle
        http = TunnelHttp(sessions: { [link] in link.session() })
    }

    func ready(timeoutMs: Int64) -> Bool {
        link.start(reason: "reply")
        return link.awaitSettled(timeoutMs: timeoutMs).kind == .ready && link.session() != nil
    }

    func send(method: String, path: String, headers: [String: String], body: [UInt8]?, timeoutMs: Int64) throws -> ReplyAnswer {
        let answer = try http.send(method: method, path: path, headers: headers, body: body, timeoutMs: timeoutMs)
        return ReplyAnswer(status: answer.status, body: answer.body)
    }

    func close() {
        if !hadWarm && relay.warming(serverId) {
            relay.releaseWarm(serverId)
        } else if wasIdle {
            // The on-screen link was stopped (its page left the screen): leave it stopped.
            link.stop()
        }
    }
}
