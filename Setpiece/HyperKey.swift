import AppKit
import CoreGraphics
import Carbon.HIToolbox
import OSLog
import Observation

private let hyperLog = Logger(subsystem: "dev.layoutkeeper.LayoutKeeper", category: "hyperkey")

/// Caps Lock as a Hyper key (⌃⌥⇧⌘), the safe way:
///
/// - `hidutil` remaps Caps Lock to F18 on each keyboard, *adding* one entry to that
///   keyboard's `UserKeyMapping` and later removing just that entry, so mappings from
///   System Settings › Keyboard › Modifier Keys (kept in the same property) stay.
///   If Caps Lock is already remapped, it isn't touched and Settings says why.
/// - An event tap turns F18 into ⌃⌥⇧⌘ held: while F18 is down, key events get the
///   four modifiers, and F18 itself is swallowed.
/// - Only while Setpiece runs: the entry is removed at quit and when the setting
///   is turned off. Keyboards changed are recorded in defaults before the change, so
///   a crash's leftover entry is removed at the next launch.
///
/// Everything that reads, merges or decides is a pure function on `HyperKey`.
enum HyperKey {
    /// One `UserKeyMapping` entry: HID usage page 7 (keyboard) in the top 32 bits.
    struct Mapping: Hashable, Sendable {
        var src: UInt64
        var dst: UInt64
    }

    static let capsLock: UInt64 = 0x7_0000_0039
    static let f18: UInt64 = 0x7_0000_006D
    /// Setpiece's own entry, the only one it ever adds or removes.
    static let ours = Mapping(src: capsLock, dst: f18)
    /// F18's virtual key code, what the event tap sees.
    static let f18KeyCode = Int64(kVK_F18)
    static let hyperFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
    /// The same four as Carbon modifier bits, how `HotKeys` stores a ⌃⌥⇧⌘ shortcut.
    static let hyperCarbonModifiers: UInt32 = {
        let all: KeyCombo.Modifiers = [.control, .option, .shift, .command]
        return all.rawValue
    }()

    // MARK: Keyboards

    /// A keyboard service as `hidutil list` shows it. `id` is how it's recorded in
    /// defaults and is enough to address it again (its `--matching`).
    struct Keyboard: Hashable, Sendable {
        var vendorID: Int
        var productID: Int
        var locationID: Int
        var product: String = ""

        var id: String { "\(vendorID)-\(productID)-\(locationID)" }

        init(vendorID: Int, productID: Int, locationID: Int, product: String = "") {
            self.vendorID = vendorID
            self.productID = productID
            self.locationID = locationID
            self.product = product
        }

        init?(id: String) {
            let parts = id.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.count == 3, let v = parts[0], let p = parts[1], let l = parts[2] else { return nil }
            self.init(vendorID: v, productID: p, locationID: l)
        }

        /// `hidutil property --matching` for just this keyboard's keyboard service
        /// (the built-in trackpad shares its vendor, product and location).
        var matching: String {
            "{\"VendorID\":\(vendorID),\"ProductID\":\(productID),\"LocationID\":\(locationID),\"PrimaryUsagePage\":1,\"PrimaryUsage\":6}"
        }
    }

    // MARK: hidutil commands

    static let listArguments = ["list", "--matching", "keyboard"]

    static func getArguments(_ keyboard: Keyboard) -> [String] {
        ["property", "--matching", keyboard.matching, "--get", "UserKeyMapping"]
    }

    static func setArguments(_ keyboard: Keyboard, _ mappings: [Mapping]) -> [String] {
        ["property", "--matching", keyboard.matching, "--set", setValue(mappings)]
    }

    /// `{"UserKeyMapping":[{"HIDKeyboardModifierMappingSrc":…,"HIDKeyboardModifierMappingDst":…}]}`.
    static func setValue(_ mappings: [Mapping]) -> String {
        let entries = mappings.map {
            "{\"HIDKeyboardModifierMappingSrc\":\($0.src),\"HIDKeyboardModifierMappingDst\":\($0.dst)}"
        }
        return "{\"UserKeyMapping\":[" + entries.joined(separator: ",") + "]}"
    }

    // MARK: Parsing hidutil's output

    /// The keyboard services in `hidutil list --matching keyboard`: the rows of its
    /// Services table with usage page 1, usage 6. Columns: VendorID ProductID
    /// LocationID UsagePage Usage RegistryID Transport Class Product… UserClass Built-In.
    static func keyboards(fromList output: String) -> [Keyboard] {
        var result: [Keyboard] = []
        var inServices = false
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("Services:") { inServices = true; continue }
            if trimmed.hasPrefix("Devices:") { inServices = false; continue }
            guard inServices, !trimmed.isEmpty, !trimmed.hasPrefix("VendorID") else { continue }
            let cols = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            guard cols.count >= 8, let v = number(cols[0]), let p = number(cols[1]), let l = number(cols[2]),
                  number(cols[3]) == 1, number(cols[4]) == 6 else { continue }
            let product = cols.count > 10 ? cols[8..<(cols.count - 2)].joined(separator: " ") : ""
            let keyboard = Keyboard(vendorID: v, productID: p, locationID: l, product: product)
            if !result.contains(where: { $0.id == keyboard.id }) { result.append(keyboard) }
        }
        return result
    }

    /// The mapping in `hidutil property --matching … --get UserKeyMapping`, or nil when
    /// it can't be told for sure (no service, a value it can't read, or services that
    /// disagree): then the keyboard is left alone.
    static func mappings(fromGet output: String) -> [Mapping]? {
        var values: [String] = []
        for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let s = String(line)
            if let match = s.firstMatch(of: /^\s*[0-9A-Fa-fx]+\s+UserKeyMapping\s+(.*)$/) {
                values.append(String(match.1))
            } else if !values.isEmpty {
                values[values.count - 1] += "\n" + s
            }
        }
        guard !values.isEmpty else { return nil }
        let parsed = values.map(mappings(fromValue:))
        guard let first = parsed[0], parsed.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    /// One value: "(null)", an empty array, or an array of dictionaries with
    /// `HIDKeyboardModifierMappingSrc` and `…Dst` (CF's description, or JSON).
    static func mappings(fromValue raw: String) -> [Mapping]? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text == "(null)" || text.isEmpty { return [] }
        guard text.hasPrefix("(") || text.hasPrefix("[") else { return nil }
        var result: [Mapping] = []
        var rest = Substring(text)
        while let block = rest.firstMatch(of: /\{([^{}]*)\}/) {
            let body = String(block.1)
            guard let src = field("Src", in: body), let dst = field("Dst", in: body) else { return nil }
            result.append(Mapping(src: src, dst: dst))
            rest = rest[block.range.upperBound...]
        }
        // Anything but brackets and separators outside the dictionaries is unexpected.
        let outside = text.replacing(/\{[^{}]*\}/, with: "").filter { !"()[], \n\t\r".contains($0) }
        return outside.isEmpty ? result : nil
    }

    private static func field(_ name: String, in body: String) -> UInt64? {
        let pattern = try! Regex<(Substring, Substring)>(
            "HIDKeyboardModifierMapping" + name + "\"?\\s*[=:]\\s*\"?(0x[0-9A-Fa-f]+|[0-9]+)")
        guard let match = body.firstMatch(of: pattern) else { return nil }
        let value = String(match.1)
        return value.hasPrefix("0x") ? UInt64(value.dropFirst(2), radix: 16) : UInt64(value)
    }

    private static func number(_ s: String) -> Int? {
        let lower = s.lowercased()
        return lower.hasPrefix("0x") ? Int(lower.dropFirst(2), radix: 16) : Int(lower)
    }

    // MARK: Merging

    enum Addition: Equatable, Sendable {
        /// Set this mapping (the old one plus Setpiece's entry).
        case set([Mapping])
        /// Setpiece's entry is already there.
        case alreadyThere
        /// Caps Lock is already remapped (to `dst`): leave it.
        case capsLockTaken(dst: UInt64)
        /// Some key already maps to or from F18: leave it.
        case f18Taken
    }

    /// Setpiece's entry added to a keyboard's mapping, keeping every other entry.
    /// A Caps Lock → Caps Lock entry does nothing, so it's replaced by ours (and not
    /// put back on removal, which behaves the same).
    static func adding(to current: [Mapping]) -> Addition {
        if current.contains(ours) { return .alreadyThere }
        if let other = current.first(where: { $0.src == capsLock && $0.dst != capsLock }) {
            return .capsLockTaken(dst: other.dst)
        }
        if current.contains(where: { $0.src == f18 || $0.dst == f18 }) { return .f18Taken }
        return .set(current.filter { $0.src != capsLock } + [ours])
    }

    /// The mapping without Setpiece's entry, or nil when it isn't there.
    static func removing(from current: [Mapping]) -> [Mapping]? {
        guard current.contains(ours) else { return nil }
        return current.filter { $0 != ours }
    }

    /// "Escape", "Control", or the usage in hex, for the Settings message.
    static func keyName(_ usage: UInt64) -> String {
        let names: [UInt64: String] = [
            0x7_0000_0029: "Escape", 0x7_0000_00E0: "Control", 0x7_0000_00E1: "Shift",
            0x7_0000_00E2: "Option", 0x7_0000_00E3: "Command", 0x7_0000_00E4: "Control",
            0x7_0000_00E5: "Shift", 0x7_0000_00E6: "Option", 0x7_0000_00E7: "Command",
            0xFF_0000_0003: "Globe", 0x7_0000_0000: "No Action", 0x7_0000_002A: "Delete",
        ]
        return names[usage] ?? String(format: "key 0x%llX", usage)
    }

    static func takenReason(_ addition: Addition, keyboard: Keyboard) -> String? {
        let on = keyboard.product.isEmpty ? "" : " on \(keyboard.product)"
        switch addition {
        case .capsLockTaken(let dst):
            return "Caps Lock is already set to \(keyName(dst))\(on) (System Settings › Keyboard › Keyboard Shortcuts › Modifier Keys, or another app), so Setpiece leaves it alone."
        case .f18Taken:
            return "F18 is already used by a key mapping\(on), so Caps Lock can't be turned into Hyper."
        case .set, .alreadyThere:
            return nil
        }
    }

    // MARK: The event tap

    enum TapEvent: Sendable { case keyDown, keyUp, other }

    struct TapDecision: Equatable, Sendable {
        /// Drop the event (F18 itself, or a key Setpiece's own shortcut took).
        var swallow: Bool
        /// The event's new flags, nil to leave them.
        var flags: CGEventFlags?
        /// Whether Hyper is held after this event.
        var held: Bool
        /// Run Setpiece's own shortcut for this key (`HotKeys.action`).
        var fire: Bool = false
    }

    /// F18 down holds Hyper and F18 up lets it go, both swallowed; while it's held,
    /// other keys get ⌃⌥⇧⌘ added. Everything else passes untouched.
    ///
    /// `ownShortcut`: the key with ⌃⌥⇧⌘ is one of Setpiece's shortcuts. Carbon's
    /// hotkeys don't see the modifiers added here (they never fired from Caps Lock), so
    /// such a key is fired from the tap instead and swallowed, down and up, so Carbon
    /// can't fire it a second time. A held key's repeats are swallowed but don't fire
    /// again, as a Carbon hotkey fires once per press.
    static func decide(_ event: TapEvent, keyCode: Int64, flags: CGEventFlags, held: Bool,
                       ownShortcut: Bool = false, autorepeat: Bool = false) -> TapDecision {
        switch event {
        case .keyDown where keyCode == f18KeyCode:
            return TapDecision(swallow: true, flags: nil, held: true)
        case .keyUp where keyCode == f18KeyCode:
            return TapDecision(swallow: true, flags: nil, held: false)
        case .keyDown where held && ownShortcut:
            return TapDecision(swallow: true, flags: nil, held: held, fire: !autorepeat)
        case .keyUp where held && ownShortcut:
            return TapDecision(swallow: true, flags: nil, held: held)
        case .keyDown, .keyUp:
            return TapDecision(swallow: false, flags: held ? flags.union(hyperFlags) : nil, held: held)
        case .other:
            return TapDecision(swallow: false, flags: nil, held: held)
        }
    }
}

// MARK: - Real modifier keys

extension HyperKey {
    /// One modifier key event to post: the key, down or up, and the flags held after it.
    struct ModifierEvent: Equatable, Sendable {
        var keyCode: CGKeyCode
        var down: Bool
        var flags: CGEventFlags
    }

    /// ⌃⌥⇧⌘ as keys, in the order they're pressed.
    static let modifierKeys: [(CGKeyCode, CGEventFlags)] = [
        (CGKeyCode(kVK_Control), .maskControl), (CGKeyCode(kVK_Option), .maskAlternate),
        (CGKeyCode(kVK_Shift), .maskShift), (CGKeyCode(kVK_Command), .maskCommand),
    ]

    /// The ⌃⌥⇧⌘ key events that make holding Caps Lock really hold ⌃⌥⇧⌘: pressed in
    /// order when it goes down, each event's flags the modifiers down so far; let go in
    /// reverse when it comes up. Posted as if from the keyboard, they change the modifier
    /// state other apps' system-wide hotkeys (Carbon's, like Setpiece's own) are
    /// matched against, which the flags added to a key event don't (live check Y2/Y3).
    static func modifierEvents(down: Bool) -> [ModifierEvent] {
        if down {
            var flags: CGEventFlags = []
            return modifierKeys.map { key, flag in
                flags.insert(flag)
                return ModifierEvent(keyCode: key, down: true, flags: flags)
            }
        }
        var flags = hyperFlags
        return modifierKeys.reversed().map { key, flag in
            flags.remove(flag)
            return ModifierEvent(keyCode: key, down: false, flags: flags)
        }
    }
}

/// Posts modifier key events; tests pass a fake that records them instead.
@MainActor
protocol HyperModifierPosting: AnyObject {
    func post(_ events: [HyperKey.ModifierEvent])
}

/// Posts them as flags-changed events at the HID level, from the HID system state, so
/// the system's modifier state changes as if the keys were pressed. Needs Accessibility.
@MainActor
final class HIDModifierPoster: HyperModifierPosting {
    private let source = CGEventSource(stateID: .hidSystemState)

    func post(_ events: [HyperKey.ModifierEvent]) {
        for e in events {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: e.keyCode, keyDown: e.down) else {
                hyperLog.error("couldn't make a modifier key event")
                continue
            }
            event.type = .flagsChanged
            event.flags = e.flags
            event.post(tap: .cghidEventTap)
        }
    }
}

/// Posts nothing: the default, so a controller made without one never touches the keyboard.
@MainActor
final class NoModifierPoster: HyperModifierPosting {
    func post(_ events: [HyperKey.ModifierEvent]) {}
}

// MARK: - Letting go if Setpiece dies

/// A second process that lets go of ⌃⌥⇧⌘ if Setpiece dies holding them, however
/// it dies (a crash, `kill -9`, Force Quit): nothing in a dead process can post the
/// releases, so something outside it has to.
///
/// It's Setpiece's own executable run with `argument` (see `main.swift`), so it has
/// the same Accessibility access. Setpiece writes one byte to its standard input
/// each time Hyper is held or let go. When the pipe closes, which the kernel does
/// whenever Setpiece exits, the watchdog lets go if the last byte said held, then
/// exits. It ignores SIGTERM, SIGINT and SIGHUP, so `killall Setpiece` (which
/// matches it too) still leaves it to let go once Setpiece is gone.
enum HyperWatchdog {
    static let argument = "--hyper-modifier-watchdog"
    static let heldByte = UInt8(ascii: "1")
    static let releasedByte = UInt8(ascii: "0")

    static func byte(held: Bool) -> UInt8 { held ? heldByte : releasedByte }

    /// Whether Hyper is held after these bytes, from `held`. Other bytes change nothing.
    static func held(after bytes: some Sequence<UInt8>, from held: Bool) -> Bool {
        bytes.reduce(held) { held, byte in
            byte == heldByte ? true : byte == releasedByte ? false : held
        }
    }

    /// Reads `fd` until it's closed (or fails) and says whether Hyper was held then.
    nonisolated static func waitForClose(_ fd: Int32) -> Bool {
        var held = false
        var buffer = [UInt8](repeating: 0, count: 64)
        while true {
            let n = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
            if n > 0 {
                held = Self.held(after: buffer[0..<n], from: held)
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                return held
            }
        }
    }

    /// The watchdog's whole life: wait for Setpiece to go, then let go if it held.
    /// Returns whether it let go.
    @MainActor @discardableResult
    static func watch(_ fd: Int32, poster: HyperModifierPosting) -> Bool {
        guard waitForClose(fd) else { return false }
        poster.post(HyperKey.modifierEvents(down: false))
        return true
    }

    /// `main.swift`, when run with `argument`: never returns.
    @MainActor
    static func runAndExit() -> Never {
        for sig in [SIGTERM, SIGINT, SIGHUP] { signal(sig, SIG_IGN) }
        // The event source and its access are set up now, while Setpiece is alive.
        let poster = HIDModifierPoster()
        if !CGPreflightPostEventAccess() { hyperLog.error("watchdog can't post key events") }
        if watch(STDIN_FILENO, poster: poster) {
            hyperLog.notice("Setpiece went away holding ⌃⌥⇧⌘; let go of them")
        }
        exit(0)
    }
}

/// Keeps something outside Setpiece told whether ⌃⌥⇧⌘ are held; tests pass a fake.
@MainActor
protocol HyperModifierGuarding: AnyObject {
    /// Hyper is on: be ready before Caps Lock can go down.
    func start()
    /// Before ⌃⌥⇧⌘ are pressed (true) and after they're let go (false).
    func held(_ held: Bool)
    /// Hyper is off and ⌃⌥⇧⌘ are let go.
    func stop()
}

/// Guards nothing: the default, so a controller made without one starts no process.
@MainActor
final class NoModifierGuard: HyperModifierGuarding {
    func start() {}
    func held(_ held: Bool) {}
    func stop() {}
}

/// Runs `HyperWatchdog` as a child process with a pipe to its standard input.
@MainActor
final class HyperWatchdogProcess: HyperModifierGuarding {
    private var pid: pid_t = 0
    private var writer: Int32 = -1
    /// The running watchdog's process ID, 0 when there's none.
    var childPID: pid_t { writer >= 0 ? pid : 0 }

    func start() {
        guard writer < 0 else { return }
        guard let path = Bundle.main.executableURL?.path else { return }
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else {
            hyperLog.error("couldn't make the watchdog's pipe")
            return
        }
        let (reader, writeEnd) = (fds[0], fds[1])
        // Setpiece's end: never passed to another child, and a write to a gone
        // watchdog fails instead of killing Setpiece with SIGPIPE.
        _ = fcntl(writeEnd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(writeEnd, F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, reader, STDIN_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Only the descriptors above reach the watchdog: if it got its own pipe's
        // write end, the pipe would never close and it would never let go.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        var child: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup(HyperWatchdog.argument), nil]
        // It needs no environment, and mustn't get one that loads libraries into it
        // (the test host's DYLD_INSERT_LIBRARIES).
        let envp: [UnsafeMutablePointer<CChar>?] = [strdup("PATH=/usr/bin:/bin"), nil]
        defer { (argv + envp).forEach { free($0) } }
        let status = posix_spawn(&child, path, &actions, &attributes, argv, envp)
        close(reader)
        guard status == 0 else {
            hyperLog.error("couldn't start the watchdog: \(status)")
            close(writeEnd)
            return
        }
        pid = child
        writer = writeEnd
    }

    func held(_ held: Bool) {
        if writer < 0 { start() }
        if send(held) { return }
        // It died (it shouldn't): start another and tell it.
        hyperLog.error("the watchdog went away; starting another")
        stop()
        start()
        _ = send(held)
    }

    func stop() {
        guard writer >= 0 else { return }
        // Closing the pipe is what tells the watchdog to exit; it lets go of nothing,
        // as ⌃⌥⇧⌘ were let go (and said so) first.
        close(writer)
        writer = -1
        let child = pid
        pid = 0
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            _ = waitpid(child, &status, 0)
        }
    }

    private func send(_ held: Bool) -> Bool {
        guard writer >= 0 else { return false }
        var byte = HyperWatchdog.byte(held: held)
        return write(writer, &byte, 1) == 1
    }
}

// MARK: - Running hidutil

/// Runs `hidutil`; tests pass a fake that records the arguments instead.
protocol HIDUtilRunning {
    /// Exit status and standard output.
    func run(_ arguments: [String]) -> (status: Int32, output: String)
}

struct HIDUtil: HIDUtilRunning {
    func run(_ arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/hidutil")
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            hyperLog.error("couldn't run hidutil: \(error.localizedDescription, privacy: .public)")
            return (-1, "")
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

// MARK: - The event tap

/// Installs and removes the F18 → Hyper tap; tests pass a fake, so no test installs one.
@MainActor
protocol HyperTapInstalling: AnyObject {
    /// False when the tap can't be made (no Accessibility access). `shortcut` gives
    /// Setpiece's own action for a key pressed with Hyper (nil if none), which the
    /// tap passes to `fire` instead of letting the key through.
    func install(onHeldChange: @escaping @MainActor (Bool) -> Void,
                 shortcut: @escaping @MainActor (_ keyCode: UInt32) -> HotKeyAction?,
                 fire: @escaping @MainActor (HotKeyAction) -> Void) -> Bool
    func remove()
}

/// A session event tap on the main run loop. Needs Accessibility, which Setpiece
/// already asks for (`AX.requestTrust`).
@MainActor
final class HyperEventTap: HyperTapInstalling {
    /// What the C callback reaches through its user info pointer. Only touched on the
    /// main run loop, where the tap's source is.
    fileprivate final class Box: @unchecked Sendable {
        var held = false
        var port: CFMachPort?
        var onHeldChange: (@MainActor (Bool) -> Void)?
        var shortcut: (@MainActor (UInt32) -> HotKeyAction?)?
        var fire: (@MainActor (HotKeyAction) -> Void)?
    }

    private var box: Box?
    private var source: CFRunLoopSource?

    func install(onHeldChange: @escaping @MainActor (Bool) -> Void,
                 shortcut: @escaping @MainActor (UInt32) -> HotKeyAction?,
                 fire: @escaping @MainActor (HotKeyAction) -> Void) -> Bool {
        remove()
        let box = Box()
        box.onHeldChange = onHeldChange
        box.shortcut = shortcut
        box.fire = fire
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue) | CGEventMask(1 << CGEventType.keyUp.rawValue)
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .defaultTap, eventsOfInterest: mask,
                                           callback: hyperTapCallback, userInfo: Unmanaged.passUnretained(box).toOpaque())
        else { return false }
        box.port = port
        let source = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        self.box = box
        self.source = source
        return true
    }

    func remove() {
        if let port = box?.port {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        source = nil
        box = nil
    }
}

/// The tap's callback, on the main run loop (where its source is added).
private func hyperTapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                              info: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let info else { return Unmanaged.passUnretained(event) }
    let box = Unmanaged<HyperEventTap.Box>.fromOpaque(info).takeUnretainedValue()
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let port = box.port { CGEvent.tapEnable(tap: port, enable: true) }
        // Caps Lock's release may have gone by while the tap was off: let go of Hyper
        // now rather than leave ⌃⌥⇧⌘ held down.
        if box.held {
            box.held = false
            MainActor.assumeIsolated { box.onHeldChange?(false) }
        }
        return Unmanaged.passUnretained(event)
    }
    let kind: HyperKey.TapEvent = type == .keyDown ? .keyDown : type == .keyUp ? .keyUp : .other
    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    // Only looked up while Hyper is held, for keys other than F18 itself.
    var action: HotKeyAction?
    if box.held, kind != .other, keyCode != HyperKey.f18KeyCode, keyCode >= 0, keyCode <= Int64(UInt32.max) {
        action = MainActor.assumeIsolated { box.shortcut?(UInt32(keyCode)) }
    }
    let decision = HyperKey.decide(kind, keyCode: keyCode, flags: event.flags, held: box.held,
                                   ownShortcut: action != nil,
                                   autorepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
    if decision.held != box.held {
        box.held = decision.held
        let held = decision.held
        MainActor.assumeIsolated { box.onHeldChange?(held) }
    }
    if decision.fire, let action {
        // After the tap returns: a restore mustn't hold up the keyboard.
        let fire = box.fire
        DispatchQueue.main.async { MainActor.assumeIsolated { fire?(action) } }
    }
    if decision.swallow { return nil }
    if let flags = decision.flags { event.flags = flags }
    return Unmanaged.passUnretained(event)
}

// MARK: - The controller

/// Applies and removes the Hyper key as the setting and the app's life say.
@MainActor
@Observable
final class HyperKeyController {
    enum State: Equatable {
        case off
        case on
        /// Not applied, with why (Caps Lock already remapped, no access…).
        case blocked(String)
    }

    private(set) var state: State = .off
    /// Caps Lock (F18) is down right now; the shortcut recorder shows ⌃⌥⇧⌘ for it.
    private(set) var isHeld = false

    static let needsAccessMessage = "Caps Lock as Hyper needs Accessibility access for Setpiece; it turns on once access is given."

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let runner: HIDUtilRunning
    @ObservationIgnored private let tap: HyperTapInstalling
    /// False in the test host: nothing is run or installed.
    @ObservationIgnored private let enabled: Bool
    @ObservationIgnored private var tapInstalled = false
    /// Setpiece's own action for a key pressed with ⌃⌥⇧⌘ (`HotKeys.action`), and
    /// how to run it; set by the app. The tap fires these itself (`HyperKey.decide`).
    @ObservationIgnored var shortcutAction: @MainActor (UInt32) -> HotKeyAction? = { _ in nil }
    @ObservationIgnored var performShortcut: @MainActor (HotKeyAction) -> Void = { _ in }

    /// Posts the real ⌃⌥⇧⌘ key events while Caps Lock is held (`HyperKey.modifierEvents`).
    @ObservationIgnored private let modifiers: HyperModifierPosting
    /// Lets go of ⌃⌥⇧⌘ if Setpiece dies holding them (`HyperWatchdog`).
    @ObservationIgnored private let guardian: HyperModifierGuarding

    init(settings: AppSettings, runner: HIDUtilRunning, tap: HyperTapInstalling, enabled: Bool,
         modifiers: HyperModifierPosting = NoModifierPoster(),
         guardian: HyperModifierGuarding = NoModifierGuard()) {
        self.settings = settings
        self.runner = runner
        self.tap = tap
        self.enabled = enabled
        self.modifiers = modifiers
        self.guardian = guardian
    }

    /// The app's own: real `hidutil`, tap, modifier keys and watchdog, except in the test host.
    static func live(settings: AppSettings) -> HyperKeyController {
        HyperKeyController(settings: settings, runner: HIDUtil(), tap: HyperEventTap(),
                           enabled: mayRun(environment: ProcessInfo.processInfo.environment),
                           modifiers: HIDModifierPoster(), guardian: HyperWatchdogProcess())
    }

    /// Caps Lock went down or up (or the tap lost track of it): ⌃⌥⇧⌘ are pressed or let
    /// go for real, once per change, so other apps' system-wide hotkeys see Hyper too.
    /// The watchdog and the defaults record hear of a press before it happens and of a
    /// release after it, so whenever Setpiece dies, they never think nothing's held
    /// while something is.
    private func heldChanged(_ held: Bool) {
        guard held != isHeld else { return }
        isHeld = held
        if held {
            heldRecord = true
            guardian.held(true)
            modifiers.post(HyperKey.modifierEvents(down: true))
        } else {
            modifiers.post(HyperKey.modifierEvents(down: false))
            guardian.held(false)
            heldRecord = false
        }
    }

    /// Never in the test host: no `hidutil`, no event tap.
    nonisolated static func mayRun(environment: [String: String]) -> Bool {
        !OnboardingPolicy.isTestHost(environment)
    }

    /// At launch: first let go of ⌃⌥⇧⌘ and remove any entry a crash left behind, then
    /// apply if it's on.
    func start() {
        guard enabled else { return }
        if heldRecord {
            // Both Setpiece and its watchdog went away while ⌃⌥⇧⌘ were held (say
            // `killall -9`): let go now. Releasing keys that aren't down does nothing.
            hyperLog.notice("letting go of ⌃⌥⇧⌘ left held by the last run")
            modifiers.post(HyperKey.modifierEvents(down: false))
            heldRecord = false
        }
        if !appliedKeyboardIDs.isEmpty {
            hyperLog.notice("removing Caps Lock mapping left from the last run")
            removeMapping()
        }
        if settings.capsLockHyper { apply() }
    }

    /// The Settings toggle.
    func setEnabled(_ on: Bool) {
        settings.capsLockHyper = on
        guard enabled else { return }
        if on { apply() } else { turnOff() }
    }

    /// At quit: Caps Lock goes back to normal.
    func stop() {
        guard enabled else { return }
        turnOff()
    }

    /// Accessibility was just granted: try again if it's what was missing.
    func accessChanged() {
        guard enabled, settings.capsLockHyper, state == .blocked(Self.needsAccessMessage) else { return }
        apply()
    }

    private func turnOff() {
        removeMapping()
        removeTap()
        state = .off
    }

    private func apply() {
        // The tap first: without it, F18 would be a dead Caps Lock.
        if !tapInstalled {
            tapInstalled = tap.install(
                onHeldChange: { [weak self] held in self?.heldChanged(held) },
                shortcut: { [weak self] keyCode in self?.shortcutAction(keyCode) },
                fire: { [weak self] action in self?.performShortcut(action) })
        }
        guard tapInstalled else {
            hyperLog.notice("event tap not installed; Caps Lock left alone")
            removeMapping()
            state = .blocked(Self.needsAccessMessage)
            return
        }
        // Before Caps Lock can go down: from now on a crash can't leave ⌃⌥⇧⌘ held.
        guardian.start()
        let keyboards = HyperKey.keyboards(fromList: runner.run(HyperKey.listArguments).output)
        var changes: [(HyperKey.Keyboard, [HyperKey.Mapping])] = []
        var applied: [String] = []
        var readable = 0
        for keyboard in keyboards {
            // A keyboard whose mapping can't be read for sure is left alone.
            guard let current = HyperKey.mappings(fromGet: runner.run(HyperKey.getArguments(keyboard)).output)
            else { continue }
            let addition = HyperKey.adding(to: current)
            if let reason = HyperKey.takenReason(addition, keyboard: keyboard) {
                removeMapping()
                removeTap()
                settings.capsLockHyper = false
                state = .blocked(reason)
                return
            }
            readable += 1
            // Only keyboards Setpiece changes are recorded: an identical entry
            // already there isn't Setpiece's (a leftover was removed at launch),
            // so it stays at quit.
            if case .set(let mappings) = addition {
                changes.append((keyboard, mappings))
                applied.append(keyboard.id)
            }
        }
        guard readable > 0 else {
            removeTap()
            state = .blocked("No keyboard's key mapping could be read, so Caps Lock was left alone.")
            return
        }
        // Recorded before changing anything, so a crash part-way is undone next launch.
        appliedKeyboardIDs = Array(Set(appliedKeyboardIDs).union(applied)).sorted()
        for (keyboard, mappings) in changes {
            let result = runner.run(HyperKey.setArguments(keyboard, mappings))
            if result.status != 0 { hyperLog.error("hidutil --set failed for \(keyboard.id, privacy: .public)") }
        }
        state = .on
    }

    /// Takes Setpiece's entry (only that) off each keyboard it was added to.
    private func removeMapping() {
        for id in appliedKeyboardIDs {
            guard let keyboard = HyperKey.Keyboard(id: id),
                  let current = HyperKey.mappings(fromGet: runner.run(HyperKey.getArguments(keyboard)).output),
                  let without = HyperKey.removing(from: current) else { continue }
            _ = runner.run(HyperKey.setArguments(keyboard, without))
        }
        appliedKeyboardIDs = []
    }

    private func removeTap() {
        if tapInstalled { tap.remove() }
        tapInstalled = false
        // Turned off or quitting with Caps Lock down: let go of ⌃⌥⇧⌘ before the tap
        // that would have seen Caps Lock come up is gone.
        heldChanged(false)
        guardian.stop()
    }

    /// Whether ⌃⌥⇧⌘ may be held by Setpiece: the launch-time recovery record.
    private var heldRecord: Bool {
        get { settings.defaults.bool(forKey: SettingsKey.capsLockHyperHeld.rawValue) }
        set {
            if newValue {
                settings.defaults.set(true, forKey: SettingsKey.capsLockHyperHeld.rawValue)
            } else {
                settings.defaults.removeObject(forKey: SettingsKey.capsLockHyperHeld.rawValue)
            }
        }
    }

    /// Keyboards Setpiece's entry may be on: the crash-recovery record.
    private var appliedKeyboardIDs: [String] {
        get { settings.defaults.stringArray(forKey: SettingsKey.capsLockHyperApplied.rawValue) ?? [] }
        set {
            if newValue.isEmpty {
                settings.defaults.removeObject(forKey: SettingsKey.capsLockHyperApplied.rawValue)
            } else {
                settings.defaults.set(newValue, forKey: SettingsKey.capsLockHyperApplied.rawValue)
            }
        }
    }
}
