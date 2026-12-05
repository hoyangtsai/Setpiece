// Setpiece's entry point.
//
// Run with `HyperWatchdog.argument`, this process is only Caps Lock as Hyper's
// watchdog: it waits for Setpiece to go away and lets go of ⌃⌥⇧⌘ if it was holding
// them, then exits, before any of the app (menu, scene bar, model) starts.

if CommandLine.arguments.dropFirst().first == HyperWatchdog.argument {
    HyperWatchdog.runAndExit()
}

SetpieceApp.main()
