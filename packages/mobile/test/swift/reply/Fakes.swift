import Foundation

let cezarId = "cezarcezarcezarcezar01"
let relayFields = RelayFields(origin: "https://relay.example.test", cezarId: cezarId, cezarKey: "x25519", deviceId: "device", port: 4100)
let relayRecord = ServerRecord(id: "r", label: "Laptop", url: nil, relay: relayFields)

/// A scripted session: whether it comes up, then one answer (or a throw) per request, in order.
final class FakeLink: ReplyLink {
    struct Sent: Equatable {
        let method: String
        let path: String
        let body: String
    }

    var up = true
    var answers: [ReplyAnswer?] = []
    var sent: [Sent] = []
    var readyWait: Int64 = -1
    var closed = 0

    func ready(timeoutMs: Int64) -> Bool {
        readyWait = timeoutMs
        return up
    }

    func send(method: String, path: String, headers: [String: String], body: [UInt8]?, timeoutMs: Int64) throws -> ReplyAnswer {
        sent.append(Sent(method: method, path: path, body: text(body)))
        guard !answers.isEmpty, let answer = answers.removeFirst() else { throw URLError(.timedOut) }
        return answer
    }

    func close() { closed += 1 }
}

func item(_ id: String, kind: String = "review", project: String = "animations", run: String = "run-1", workspace: String = "Animations",
          title: String = "Ten intro loops", summary: String = "Rendered 10 loops, waiting for review.") -> String {
    "{\"id\":\"\(id)\",\"kind\":\"\(kind)\",\"projectId\":\"\(project)\",\"runId\":\"\(run)\",\"workspace\":\"\(workspace)\",\"title\":\"\(title)\",\"summary\":\"\(summary)\",\"at\":\"2026-12-25T10:00:00.000Z\"}"
}

func latest(_ items: [String]) -> String { "{\"items\":[\(items.joined(separator: ","))]}" }
