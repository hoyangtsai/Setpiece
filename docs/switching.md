# Switching scenes and shortcuts

## Hotkeys and focus

By default ⌃⌥1 … ⌃⌥9 restore the scenes in menu order (registered with Carbon's
`RegisterEventHotKey`, so no extra permission). Every key can be changed in
Settings › Shortcuts, and the menu and the scene bar show the keys in use. If macOS
or another app already owns a combination, the menu and the Shortcuts tab say which.
On restore, Setpiece brings the scene's saved front app forward, then deals with
the apps outside the scene by its exit policy (below): by default it hides every
regular app that isn't in the scene, except the apps in Settings › Never Hidden.

## The switcher and Previous Scene

Hold ⌃ and tap Tab to open the switcher: each tap moves the highlight to the
next scene (⌃⇧Tab goes back), letting go of ⌃ switches to it, and Esc cancels.
A quick ⌃Tab switches to the scene after the active one. ⌃⌥Z goes back to the
scene before the current one; pressing it again goes forward again. Carbon hotkeys
take ⌃Tab from every app, including browsers that use it for the next tab; pick
another switcher key in Settings › Shortcuts if you want ⌃Tab back.

## Other apps (exit policy)

What switching into a scene does with the apps outside it, chosen per
scene. The scene you switch **into** decides: its own choice in
its menu (**Other Apps: …**, or `setpiece://exit?name=…&policy=…`), else the default
in Settings › General.

- **Hide** (the default): hides every regular app outside the scene.
- **Quit**: hides apps that belong to no scene, and asks the apps of *other scenes* to
  quit after the same 5-second countdown as sleep ("Switching to …", listing them).
  Cancel, Esc or `setpiece://cancel` quits nothing and hides them instead;
  switching to another scene during the countdown calls it off and leaves them to that
  switch. The apps stay visible during the countdown, so an app that asks to save
  changes can be seen. Quitting is `terminate()`, never a force quit: an app with unsaved
  changes can refuse, and is reported as still open. Before they quit, Setpiece
  records their windows, tabs and documents the way sleep does, and marks the scenes
  they belong to asleep, so switching back to one wakes it with what it had open.
  Apps in no scene are never quit (nothing could bring them back), nor are Finder,
  Setpiece, the scene's own apps, or Never Hidden apps.
- **Leave Alone**: other apps stay as they are, and the scene isn't brought forward.

Finder windows of other scenes: Finder can't be hidden for one scene without hiding
the scene's own Finder windows, so when the scene you switch into has Finder windows (or
Finder is Never Hidden), Finder windows showing another scene's folders, and none of
this scene's, are **minimized** (never closed), and this scene's minimized Finder windows
come back before windows are placed. Off under Leave Alone; windows whose folders
can't be read, or that show no scene's folders, are left alone. A scene's folders are
those of its saved Finder windows and its [pinned folders](scenes.md#sites-and-folders), so a
folder opened from the scene bar stays with its scene too; a scene with pinned folders
keeps Finder unhidden while one of them is open, even when Finder isn't one of its
apps. A folder two scenes have goes with whichever of them is active, so it's never
minimized while either is (and a third scene minimizes it as usual).

`last-run.json`'s `restore` reports `exitPolicy`, `hidden`, `quitPending` (written
when the countdown starts), then `quit`, `stillOpen`, `freedBytes`, `scenesPutToSleep`
or `quitCancelled` (written again when it ends), and `finderMinimized` / `finderRestored`.

## Changing the keys

In Settings › Shortcuts, click a shortcut and press the new keys. Esc cancels,
Delete (or the ⓧ button) removes the shortcut, and **Restore Defaults** puts every
key back. A shortcut needs ⌃, ⌥ or ⌘ (F-keys work alone). While you record,
Setpiece's own hotkeys are paused so the keys reach the recorder.

- **Scene Switcher**: the switcher's modifiers are the ones you hold. Record, say,
  ⌥\` and the switcher opens on ⌥\`, steps with \`, steps back with ⌥⇧\`, and switches
  when you let go of ⌥. With several modifiers (⌃⌥Tab), letting go of any of them
  switches. ⇧ can't be one of them, since it means "back".
- **Scenes**: a key you record stays with that scene, by its id, so it doesn't move
  when scenes are added, deleted or reordered. Scenes you haven't set keep the
  default ⌃⌥N for their place in the menu, which does follow menu order. A default
  gives way to a key you've recorded: record ⌃⌥1 for your third scene and the first
  scene simply has no key, rather than the two clashing.
- **Conflicts**: if you record a key that another action already has, both rows
  show a warning and only one works (the switcher first, then Previous Scene, then
  scenes in menu order).

Key names are shown by position on a US keyboard (Carbon hotkeys are by key
position), so on other layouts a letter's label can differ from its keycap.

## Caps Lock as Hyper

**Use Caps Lock as Hyper (⌃⌥⇧⌘)** in Settings › Shortcuts (off by default) makes
holding Caps Lock the same as holding ⌃⌥⇧⌘, while Setpiece runs: record
Caps Lock+K for a scene and it shows as ⌃⌥⇧⌘K, and Hyper combos reach other apps
too. Caps Lock no longer toggles caps while it's on. Hyper includes ⇧, so it can't
be the switcher's key.

How it's done, safely:

- Caps Lock is remapped to F18 with `hidutil`, keyboard by keyboard, by *adding* one
  entry to that keyboard's `UserKeyMapping` and later removing just that entry. Any
  Modifier Keys remapping from System Settings (kept in the same property) stays.
- If Caps Lock is already remapped (say to Escape), or F18 is already in a mapping,
  nothing is changed and Settings says why. A keyboard whose mapping can't be read
  for sure is left alone.
- An event tap turns F18 into Hyper: F18 itself is swallowed and keys pressed while
  it's down get ⌃⌥⇧⌘. The tap needs Accessibility; without it Caps Lock stays as it
  is, and Hyper turns on once access is given.
- System-wide hotkeys (Carbon's, Setpiece's own and other apps' like Raycast or
  Alfred) don't look at a key event's flags but at which modifier keys are down. So
  while Caps Lock is held, Setpiece also presses ⌃⌥⇧⌘ for real (modifier key
  events posted as if from the keyboard) and lets them go when it comes up. It lets
  go too when you turn the setting off or quit with Caps Lock down, and if macOS
  pauses the tap (which could miss Caps Lock coming up).
- When a key pressed with Caps Lock is one of Setpiece's own shortcuts, the tap
  runs it itself and swallows the key, so it fires once per press.
- If Setpiece crashes or is killed while Caps Lock is held, ⌃⌥⇧⌘ are let go
  anyway. While Hyper is on, a small watchdog runs beside it (Setpiece's own
  executable with `--hyper-modifier-watchdog`, so Activity Monitor shows Setpiece
  twice). Setpiece tells it through a pipe when ⌃⌥⇧⌘ are held; when Setpiece
  goes, however it goes, the pipe closes and the watchdog lets go if they were held,
  then exits. It ignores the SIGTERM of `killall Setpiece`. If both are killed at
  once (`killall -9 Setpiece`), `capsLockHyperHeld` is still set, and the next
  launch lets go. If you can't wait for that: press and release ⌃, ⌥, ⇧ and ⌘ once
  each.
- The entry is removed when you turn the setting off and when Setpiece quits.
  The keyboards changed are written to `capsLockHyperApplied` before the change, so
  if Setpiece crashes, the next launch removes the leftover entry first (and
  adds it back only if the setting is still on). A restart clears it anyway.
- A keyboard plugged in after it's turned on isn't remapped until the setting is
  turned off and on again or Setpiece restarts.
