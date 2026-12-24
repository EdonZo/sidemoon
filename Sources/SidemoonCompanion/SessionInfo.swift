import Foundation
import SidemoonCore

/// What the (i) shows about a session, and the command that opens it in Claude Code itself.
public struct SessionInfo: Equatable, Sendable {
    public enum Way: Equatable, Sendable {
        /// A background session: `claude attach`, which leaves it running.
        case attach
        /// A session that ended: `claude --resume`, in its folder.
        case resume
        /// A session not known to have ended: if a terminal still has it, it must be closed there before it is resumed.
        case closeFirst
        /// Its folder was deleted, and Claude Code only resumes a session from its folder.
        case folderGone
    }

    public let id: String
    public let name: String
    public let folder: String?
    public let way: Way
    /// Ready to paste in any terminal; nil when nothing would open it.
    public let command: String?

    /// Whether one click may open it: never a second copy of a session that is still open somewhere.
    public var canOpen: Bool { command != nil && way != .closeFirst }

    /// Nil for a chat (General): Sidemoon runs those itself, and their id means nothing to Claude Code.
    public init?(_ session: Session, checks: PathChecks = .system, home: String = NSHomeDirectory()) {
        guard session.kind != .chat else { return nil }
        id = session.id
        name = SessionList.displayName(session)
        let cwd = session.cwd.flatMap { $0.isEmpty ? nil : $0 }
        folder = cwd
        let account = ClaudeAccount.folder(transcriptPath: session.transcriptPath, home: home)
            .map { "\(Constants.ClaudeCLI.configFolderVariable)=\(ShellQuote.single($0)) " } ?? ""
        let claude = account + Constants.Paths.claudeExecutableName
        let allowed = CompanionConstants.TerminalOpen.sessionIdCharacters
        let folderMissing = cwd.map { !checks.folderExists($0) } ?? false
        if folderMissing {
            way = .folderGone
            command = nil
        } else if session.kind == .background {
            way = .attach
            let short = session.agentId ?? SessionID.short(session.id)
            command = !short.isEmpty && short.allSatisfy(\.isHexDigit) ? "\(claude) \(Constants.ClaudeCLI.attachCommand) \(short)" : nil
        } else {
            way = session.state == .ended ? .resume : .closeFirst
            let go = cwd.map { "cd \(ShellQuote.single($0)) && " } ?? ""
            command = !session.id.isEmpty && session.id.allSatisfy({ allowed.contains($0) })
                ? "\(go)\(claude) \(Constants.ClaudeCLI.resumeFlag) \(session.id)" : nil
        }
    }
}

/// Claude Code keeps each account's sessions in its own folder (`CLAUDE_CONFIG_DIR`, ~/.claude unless set), and only
/// finds a session when run with the folder it belongs to.
public enum ClaudeAccount {
    /// The folder a session belongs to, from where its transcript is (`<folder>/projects/<project>/<id>.jsonl`).
    /// Nil for the usual one, or when it is not known: nothing needs to be set then.
    public static func folder(transcriptPath: String?, home: String = NSHomeDirectory()) -> String? {
        guard let transcriptPath, transcriptPath.hasPrefix("/") else { return nil }
        let projects = URL(fileURLWithPath: transcriptPath).deletingLastPathComponent().deletingLastPathComponent()
        guard projects.lastPathComponent == Constants.ClaudeCLI.projectsFolderName else { return nil }
        let folder = projects.deletingLastPathComponent().path
        let usual = URL(fileURLWithPath: home).appendingPathComponent(Constants.ClaudeCLI.usualConfigFolderName).path
        return folder == usual ? nil : folder
    }
}
