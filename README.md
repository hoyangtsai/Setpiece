# Setpiece

[![Test](https://github.com/hoyangtsai/Setpiece/actions/workflows/test.yml/badge.svg?branch=main)](https://github.com/hoyangtsai/Setpiece/actions/workflows/test.yml)

A macOS menu bar app that saves your window layouts as **scenes** and brings them back
with one key. Make a scene for each kind of work (Coding, Design, Writing), and
switching to it opens its apps, puts every window back where it was, restores browser
tabs and Finder folders, and hides everything else.

## Features

- **Scenes from your windows**: save what's open now, or pick apps and get a starting
  layout. Layouts are kept per display setup.
- **Fast switching**: ⌃⌥1 … ⌃⌥9, a ⌃Tab switcher, ⌃⌥Z for the previous scene, and
  optionally Caps Lock as a Hyper key.
- **Scene bar**: a dock-like strip for the active scene's apps, sites and folders,
  with Dock badges and a mini-map preview of each scene.
- **Browser and Finder aware**: restores tabs in Safari, Chrome, Brave, Edge and Arc,
  per-scene browser profiles and Arc spaces, and Finder folders.
- **Layouts**: arrangements (Main & Stack, Columns, Center Stage, Quarters), a visual
  layout editor, and optional learning as you move windows.
- **Per scene**: sleep a scene to quit its apps and wake it later, wallpaper, a
  Shortcut to run on the way in, items to open each day, notes, schedules and
  display triggers.
- **Focus**: hold other scenes' notifications, and get on-device Apple Intelligence
  suggestions for where new apps belong. Nothing leaves your Mac.
- **Automation**: Shortcuts and Siri actions, and a `setpiece://` URL scheme.

## Requirements

- macOS 15 or later (Apple Intelligence suggestions need macOS 26).
- Accessibility permission, to move other apps' windows. Setpiece isn't sandboxed,
  because window control doesn't work in the sandbox.

## Install

Install with [Homebrew](https://brew.sh) (Apple silicon Macs):

```sh
brew install --cask hoyangtsai/app/setpiece
```

Or download `Setpiece-<version>.zip` from the
[latest release](https://github.com/hoyangtsai/Setpiece/releases/latest) and move
`Setpiece.app` to Applications.

Setpiece isn't notarized by Apple yet, so macOS blocks it the first time you open it.
Open it once, then go to **System Settings › Privacy & Security** and click
**Open Anyway** next to the message about Setpiece. You only need to do this once.

Then choose **Grant Accessibility Access…** in Setpiece's menu bar menu, and a short
tour walks you through your first scene.

## Build from source

```sh
xcodegen generate
open Setpiece.xcodeproj
```

Build and run, then choose **Grant Accessibility Access…** in the menu bar menu. A
short tour walks you through making your first scene with **New Scene from Open
Windows**. See [Development](docs/development.md) for signing and running the tests.

## Documentation

| Topic | |
|---|---|
| [Getting started](docs/getting-started.md) | Permissions and the first-run tour |
| [Switching and shortcuts](docs/switching.md) | Hotkeys, the switcher, what happens to other apps, Caps Lock as Hyper |
| [Making and editing scenes](docs/scenes.md) | Adding apps, sites and folders, the scene bar, browser profiles, icons, deleting |
| [Per-scene options](docs/scene-options.md) | Sleep, wallpaper, On the Way In, open items, display triggers, schedules, notes |
| [Layouts](docs/layouts.md) | Arrangements, learning layouts, Adjust Layout |
| [Notifications and suggestions](docs/notifications-and-suggestions.md) | Holding notifications, Apple Intelligence suggestions, privacy |
| [Settings reference](docs/settings.md) | The Settings window and every `defaults` key |
| [Automation](docs/automation.md) | Shortcuts, Siri and the `setpiece://` URL scheme |
| [How restore works](docs/how-restore-works.md) | Window matching rules and where they live in the code |
| [Development](docs/development.md) | Building, signing and tests |

## License

Setpiece is released under the [MIT License](LICENSE).
