import Foundation
import Testing
@testable import SidemoonCore

/// Answers every run at once and counts them.
private final class CountingRunner: ClaudeRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var runs: Int { lock.withLock { count } }
    func run(_ args: [String], cwd: String?, stdin: Data?, timeout: TimeInterval) -> ProcessResult {
        if args.first == Constants.ClaudeCLI.agentsSubcommand {
            return ProcessResult(status: 0, stdout: Data("[]".utf8), stderr: Data(), timedOut: false)
        }
        lock.withLock { count += 1 }
        let out = #"{"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}"# + "\n"
            + #"{"type":"result","is_error":false,"result":"ok","session_id":"\#(conversation)"}"# + "\n"
        return ProcessResult(status: 0, stdout: Data(out.utf8), stderr: Data(), timedOut: false)
    }
}

/// A run from before a restart, alive until the test ends it.
private final class Leftover: @unchecked Sendable {
    private let lock = NSLock()
    private var alive = true
    let pid: Int32 = 4242
    func end() { lock.withLock { alive = false } }
    var runs: ChatRuns {
        ChatRuns(find: { [self] c in c == conversation && lock.withLock({ alive }) ? pid : nil },
                 isAlive: { [self] p in p == pid && lock.withLock { alive } })
    }
}

private let conversation = "cccccccc-0000-4000-8000-0000000a1010"
private let general = Constants.Chat.generalId

private func book() -> ChatBook {
    let b = ChatBook.inMemory()
    b.update(general, claudeSessionId: conversation, reply: "earlier answer", at: Date())
    return b
}

private func engine(_ runner: CountingRunner, _ leftover: Leftover, chats: ChatBook = book()) -> Engine {
    Engine(socketPath: "/tmp/unused-\(UUID().uuidString).sock", runner: runner,
           registry: SessionRegistry(replyReader: { _ in nil }, answerProbe: { _, _ in true }, home: "/Users/someone"),
           chats: chats, chatFolder: NSTemporaryDirectory() + "sidemoon-leftover-\(UUID().uuidString)", chatRuns: leftover.runs)
}

private func waitUntil(_ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(Constants.Timeouts.leftoverRunPoll * 5)
    while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
}

@Suite struct LeftoverChatRunTests {
    /// While a run from before a restart still continues the conversation, a new message is "busy" (it waits its turn
    /// in the companion) and no second run is started. Once that run ends, the message goes.
    @Test func aMessageWaitsForARunFromBeforeARestart() async {
        let runner = CountingRunner(), leftover = Leftover()
        let e = engine(runner, leftover)
        let first = e.send(SendRequest(session: general, text: "hi", wait: true))
        #expect(first.failure == .busy(general))
        #expect(runner.runs == 0)
        #expect(e.registry.session(general)?.state == .working)

        leftover.end()
        await waitUntil { e.registry.session(general)?.state == .idle }
        #expect(e.registry.session(general)?.state == .idle)
        let second = e.send(SendRequest(session: general, text: "hi", wait: true))
        #expect(second.ok)
        #expect(runner.runs == 1)
    }

    /// At start, a chat whose conversation a leftover run still continues shows as working until it ends.
    @Test func aLeftoverRunIsFollowedFromTheStart() async {
        let runner = CountingRunner(), leftover = Leftover()
        let e = engine(runner, leftover)
        e.adoptLeftoverChatRuns()
        #expect(e.registry.session(general)?.state == .working)
        leftover.end()
        await waitUntil { e.registry.session(general)?.state == .idle }
        #expect(e.registry.session(general)?.state == .idle)
        // The earlier answer stays; nothing is made up when the transcript cannot be read.
        #expect(e.registry.session(general)?.lastReply == "earlier answer")
    }

    /// A chat with no leftover run is answered at once, as before.
    @Test func withoutALeftoverRunNothingChanges() {
        let runner = CountingRunner(), leftover = Leftover()
        leftover.end()
        let e = engine(runner, leftover)
        e.adoptLeftoverChatRuns()
        #expect(e.send(SendRequest(session: general, text: "hi", wait: true)).ok)
        #expect(runner.runs == 1)
    }

    /// Only a one-off run that continues this very conversation counts.
    @Test func aRunIsRecognisedByItsCommandLine() {
        let c = conversation
        #expect(ChatRuns.isRun(continuing: c, arguments: ["-p", "--resume", c, "--output-format", "stream-json"]))
        #expect(ChatRuns.isRun(continuing: c, arguments: ["/opt/claude/cli.js", "--print", "--resume", c.uppercased()]))
        #expect(ChatRuns.isRun(continuing: c, arguments: ["-p", "--resume=\(c)"]))
        // Another conversation, an interactive resume, nothing at all.
        #expect(!ChatRuns.isRun(continuing: c, arguments: ["-p", "--resume", "dddddddd-0000-4000-8000-000000000000"]))
        #expect(!ChatRuns.isRun(continuing: c, arguments: ["--resume", c]))
        #expect(!ChatRuns.isRun(continuing: c, arguments: nil))
        #expect(!ChatRuns.isRun(continuing: "", arguments: ["-p", "--resume", ""]))
        // The real process list: nothing continues a made-up conversation.
        #expect(ChatRuns.system.find(c) == nil)
        #expect(ChatRuns.system.isAlive(getpid()))
    }
}
