import Foundation

let cezarA = "cezarcezarcezarcezar01"
let cezarB = "cezarcezarcezarcezar02"
func relayServer(_ id: String, _ cezarId: String, label: String) -> ServerRecord {
    ServerRecord(id: id, label: label, url: nil,
                 relay: RelayFields(origin: "https://relay.example.test", cezarId: cezarId, cezarKey: "x25519", deviceId: "device", port: 4100))
}

/// A scripted session: whether it comes up, then one answer (or a throw) per request, in order.
final class FakeLink: ReplyLink {
    var up = true
    var answers: [ReplyAnswer?] = []
    var paths: [String] = []
    var bodies: [String] = []
    var readyWait: Int64 = -1
    var closed = 0

    func ready(timeoutMs: Int64) -> Bool {
        readyWait = timeoutMs
        return up
    }

    func send(method: String, path: String, headers: [String: String], body: [UInt8]?, timeoutMs: Int64) throws -> ReplyAnswer {
        paths.append("\(method) \(path)")
        bodies.append(text(body))
        guard !answers.isEmpty, let answer = answers.removeFirst() else { throw URLError(.timedOut) }
        return answer
    }

    func close() { closed += 1 }
}

func item(_ id: String, kind: String = "review", project: String = "animations", run: String = "run-1", workspace: String = "Animations",
          title: String = "Ten intro loops", summary: String = "Rendered 10 loops.", at: String = "2026-12-25T10:00:00.000Z") -> String {
    "{\"id\":\"\(id)\",\"kind\":\"\(kind)\",\"projectId\":\"\(project)\",\"runId\":\"\(run)\",\"workspace\":\"\(workspace)\",\"title\":\"\(title)\",\"summary\":\"\(summary)\",\"at\":\"\(at)\"}"
}

func inbox(_ items: [String]) -> String { "{\"items\":[\(items.joined(separator: ","))]}" }

func ok(_ items: [String]) -> ReplyAnswer { ReplyAnswer(status: 200, body: inbox(items)) }
