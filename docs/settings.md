# Settings reference

**Settings…** (⌘, while the menu is open) opens the Settings window:

- **General**: **Launch at login** (registers Setpiece with `SMAppService`; if macOS
  wants approval, the window says so and opens System Settings › General › Login Items),
  **Other apps** (Hide, Quit or Leave Alone: the default [exit policy](switching.md#other-apps-exit-policy)), and **Appearance** (System, Light or Dark) for
  Setpiece's own panels: the scene bar and its mini-map, the switcher, note cards and the sleep countdown,
  **Scene Bar** (which display it shows on, and **Hide the Dock automatically**; see
  [Where the scene bar shows](scenes.md#where-the-scene-bar-shows)), **Learn layouts as I move windows**
  (off by default; see [Learning layouts](layouts.md#learning-layouts)), and **Show Tour…** to replay the [tour](getting-started.md#tour).
- **Never Hidden**: apps a restore never hides or quits, even when they aren't in the scene. Add
  one from the running apps or from /Applications with **+**, remove the selected ones with
  **−** or Delete.
- **Shortcuts**: the keys for the switcher, Previous Scene and each scene; see
  [Changing the keys](switching.md#changing-the-keys). **Use Caps Lock as Hyper (⌃⌥⇧⌘)**; see
  [Caps Lock as Hyper](switching.md#caps-lock-as-hyper).

Settings live in the `dev.layoutkeeper.LayoutKeeper` defaults domain and are read at
each restore, so `defaults` works too:

| Key | Type | Default |
|---|---|---|
| `capsLockHyper` | Bool: Caps Lock as Hyper (see [Caps Lock as Hyper](switching.md#caps-lock-as-hyper)); read at launch | `NO` |
| `capsLockHyperApplied` | state: the keyboards Setpiece's Caps Lock entry is on, for crash recovery | absent |
| `capsLockHyperHeld` | state: Setpiece is holding ⌃⌥⇧⌘ for Caps Lock, so a launch after a crash lets go | absent |
| `dockOfferDeclined` | Bool: **Don't Ask Again** on the offer to hide the Dock | `NO` |
| `exitPolicy` | `hide`, `quit` or `leave` | absent: from `hideOtherApps` |
| `hideOtherApps` | Bool (older; used only while `exitPolicy` is absent: `YES` hide, `NO` leave) | `YES` |
| `learnLayouts` | Bool: update the active scene's layout as you move its windows (see [Learning layouts](layouts.md#learning-layouts)) | `NO` |
| `neverHiddenApps` | array of bundle IDs | empty |
| `onboardingCompleted` | Bool: the tour was done, skipped or closed (see [Tour](getting-started.md#tour)) | `NO` |
| `panelAppearance` | `system`, `light` or `dark` | `system` |
| `sceneBarDisplay` | `main`, `pointer` or `display:<display UUID>` | `main` |
| `sceneBarDisplayName` | the chosen display's name, shown while it's unplugged | absent |
| `shortcuts` | dictionary: `switcher`, `previousScene` or `scene.<UUID>` → combo | empty (all defaults) |

A combo is its modifiers (`ctrl`, `opt`, `shift`, `cmd`) and then the virtual key code,
joined with `+`: `ctrl+opt+18` is ⌃⌥1, `opt+50` is ⌥\`. An empty string means no
shortcut; anything left out, or unreadable, keeps its default. Changes to `shortcuts`
take effect right away, without a relaunch.

Choosing in Settings writes both `exitPolicy` and `hideOtherApps` (`NO` only for Leave
Alone). Once `exitPolicy` is set, it wins over `hideOtherApps`.

```sh
defaults read dev.layoutkeeper.LayoutKeeper
defaults write dev.layoutkeeper.LayoutKeeper neverHiddenApps -array com.apple.Music
defaults write dev.layoutkeeper.LayoutKeeper shortcuts -dict switcher opt+50
```

Launch at login isn't a defaults key: macOS keeps it, under Login Items.
