import Foundation
import OSLog

private let shortcutLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "shortcuts")

/// Coming back to a scene: switching in from another scene (or none), or waking
/// it. Re-tidying the scene you're already in isn't. Notes and on-the-way-in
/// Shortcuts both go by this.
enum ComingBack {
    static func isComingBack(scene: UUID, activeBefore: UUID?, woke: Bool) -> Bool {
        woke || activeBefore != scene
    }
}

/// How a scene's on-the-way-in Shortcut run went, for last-run.json.
struct ShortcutRun: Codable, Equatable, Sendable {
    var name: String
    /// nil while it's still running (`stillRunning`) or when it couldn't start.
    var exitCode: Int32?
    var seconds: Double
    /// Still going when restore finished waiting; it's left to finish.
    var stillRunning = false
    /// What went wrong, from `shortcuts`' own error output when it has some.
    var error: String?

    var succeeded: Bool { exitCode == 0 }
}

/// Runs Shortcuts with the `shortcuts` command-line tool that ships with macOS,
/// which needs no Apple Events permission.
enum ShortcutRunner {
    static let tool = URL(fileURLWithPath: "/usr/bin/shortcuts")
    /// Restore waits this long for the Shortcut to finish before writing its
    /// report; a longer one keeps running.
    static let reportWait: Duration = .seconds(15)

    static func runArguments(_ name: String) -> [String] { ["run", name] }

    /// `shortcuts list` prints one name per line; blank lines and repeats are dropped.
    static func parseList(_ output: String) -> [String] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Turns a finished run into its report: a non-zero exit carries the tool's message.
    static func result(name: String, exitCode: Int32, stderr: String, seconds: Double) -> ShortcutRun {
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return ShortcutRun(name: name, exitCode: exitCode, seconds: (seconds * 100).rounded() / 100,
                           error: exitCode == 0 ? nil : (message.isEmpty ? "exited with \(exitCode)" : message))
    }

    /// The names of the user's Shortcuts.
    static func list() async -> [String] {
        let (code, out, _) = await execute(["list"], timeout: .seconds(10))
        return code == 0 ? parseList(out) : []
    }

    /// Runs `name` and returns once it finishes or after `timeout`, whichever is first.
    static func run(_ name: String, timeout: Duration = reportWait) async -> ShortcutRun {
        shortcutLog.notice("running Shortcut \(name, privacy: .public)")
        let start = ContinuousClock.now
        let (code, _, err) = await execute(runArguments(name), timeout: timeout)
        let elapsed = start.duration(to: .now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        guard let code else {
            return ShortcutRun(name: name, exitCode: nil, seconds: (seconds * 100).rounded() / 100,
                               stillRunning: err == nil, error: err)
        }
        let run = result(name: name, exitCode: code, stderr: err ?? "", seconds: seconds)
        shortcutLog.notice("Shortcut \(name, privacy: .public) exited \(code) after \(run.seconds)s")
        return run
    }

    /// Processes still running after their caller stopped waiting, kept alive until they exit.
    @MainActor private static var detached = Set<Process>()

    /// Exit code (nil: timed out, or couldn't start, with the reason in the error), stdout, stderr.
    private static func execute(_ arguments: [String], timeout: Duration) async -> (Int32?, String, String?) {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        return await withCheckedContinuation { (continuation: CheckedContinuation<(Int32?, String, String?), Never>) in
            let once = Once()
            process.terminationHandler = { p in
                let stdout = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                let stderr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                Task { @MainActor in detached.remove(p) }
                if once.claim() { continuation.resume(returning: (p.terminationStatus, stdout, stderr)) }
            }
            do {
                try process.run()
            } catch {
                if once.claim() { continuation.resume(returning: (nil, "", "couldn't start shortcuts: \(error.localizedDescription)")) }
                return
            }
            Task { @MainActor in detached.insert(process) }
            Task {
                try? await Task.sleep(for: timeout)
                if once.claim() { continuation.resume(returning: (nil, "", nil)) }
            }
        }
    }
}

/// Lets exactly one of several callbacks resume a continuation.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
