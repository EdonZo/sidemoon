import Darwin
import Foundation

/// Finds a chat's `claude -p --resume <conversation>` run that Sidemoon is not tracking: one a previous Sidemoon
/// started before it quit or restarted, which keeps running on its own. Found by its own command line, which
/// names the conversation it continues, so another chat or a session is never mistaken for it.
public struct ChatRuns: Sendable {
    /// The pid of a live run that continues `conversation`, if there is one.
    public let find: @Sendable (_ conversation: String) -> Int32?
    /// Whether that run is still going.
    public let isAlive: @Sendable (Int32) -> Bool

    public init(find: @escaping @Sendable (String) -> Int32?, isAlive: @escaping @Sendable (Int32) -> Bool) {
        self.find = find
        self.isAlive = isAlive
    }

    /// The Mac's own processes.
    public static let system = ChatRuns(
        find: { conversation in
            ProcessList.userPids().first { isRun(continuing: conversation, arguments: ProcessArguments.read(pid: $0)) }
        },
        isAlive: { pid in kill(pid, 0) == 0 || errno == EPERM })

    /// None: for tests and for an engine that should not look.
    public static let none = ChatRuns(find: { _ in nil }, isAlive: { _ in false })

    /// A one-off `claude -p` run whose `--resume` names this conversation.
    static func isRun(continuing conversation: String, arguments: [String]?) -> Bool {
        guard let args = arguments, !conversation.isEmpty else { return false }
        let cli = Constants.ClaudeCLI.self
        guard args.contains(where: cli.printFlags.contains) else { return false }
        for (i, arg) in args.enumerated() {
            if arg == cli.resumeFlag, i + 1 < args.count, args[i + 1].lowercased() == conversation.lowercased() { return true }
            if arg.lowercased() == "\(cli.resumeFlag)=\(conversation.lowercased())" { return true }
        }
        return false
    }
}

/// The current user's processes.
enum ProcessList {
    static func userPids() -> [Int32] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(count) + Constants.Limits.processListSlack)
        let filled = pids.withUnsafeMutableBufferPointer { buffer in
            proc_listallpids(buffer.baseAddress, Int32(buffer.count * MemoryLayout<Int32>.size))
        }
        guard filled > 0 else { return [] }
        let me = getpid()
        return pids.prefix(Int(filled)).filter { $0 > 1 && $0 != me }
    }
}
