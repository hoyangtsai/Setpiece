# How restore works

How Setpiece finds each saved window again and puts it back, step by step, with the file that does each part.

| Step | File |
|---|---|
| Frames are saved as fractions of a display's visible area, keyed by display UUID; layouts are stored per display setup | `Model.swift`, `Displays.swift` |
| Each AX window gets a window-server ID only if exactly one `CGWindowList` row (same PID, layer 0) is within 3 pt on x, y, width and height | `WindowServer.swift` |
| Matching order: window ID → document URL → non-empty title → on-screen window (≥ 24×24 pt visible) at the saved index, clamped. A saved file document that matches nothing is opened instead | `WindowMatcher.swift`, `LayoutEngine.swift` |
| Frames within 1.5 pt are left alone; otherwise only position, only size, or size → position → size | `FrameSetter.swift` |
| Safari, Chrome, Brave and Edge (the Chromium three share Chrome's AppleScript dictionary): each window's tabs and the showing tab are read over AppleScript and paired to AX windows by bounds (3 pt, unique). On restore a window sharing at least half its tabs is matched; missing tabs are added at its end and the saved tab is shown. A saved window whose tabs are open nowhere gets a new window at its frame. Tabs are never closed, and incognito windows aren't saved | `Browsers.swift` |
| Chrome, Brave and Edge profiles: AppleScript doesn't say which profile a window is in, so it's read from the window title, which ends with the profile's name when there's more than one, and mapped to a profile directory through the browser's `Local State` (`profile.info_cache`, read only). Each window's profile is saved with its tabs. Matching never takes a window known to be in another profile and prefers one in the same profile; a missing window opens in its profile with `open -n -b <browser> --args --profile-directory=<dir> --new-window <urls>`, then is placed over AX | `BrowserProfiles.swift` |
| A scene's browser profile (`browserProfiles`, bundle ID → profile directory): a missing window saved without a profile, or in one that's gone, opens in the scene's profile the same way; a saved window's own profile wins. Pinned sites and open-item links go to `open -n -b <browser> --args --profile-directory=<dir> <url>` (`-g` for open items), the default browser's profile first, and fall back to NSWorkspace when the scene names none or `open` fails | `BrowserProfiles.swift` (`SceneBrowserProfiles`) |
| Arc: each window's space and that space's tabs (pinned and unpinned; favorites are shared and left out) are read over Arc's own AppleScript dictionary. Arc gives windows no bounds, so they pair to AX windows by unique title, then in order. On restore the window showing the saved space is matched, else any Arc window (spaces belong to the app, so any window can show one); it's switched to the space (by id, else by title), missing tabs are added there and the saved tab is selected. A missing window is opened, switched and filled, then placed over AX | `Arc.swift` |
| Finder: each window's folders are read over AppleScript (Finder lists every tab as its own window; entries sharing a frame are tabs when only one AX window has that frame) and treated like tabs, so windows match by folder. A missing window reopens on the folder that was in front; Finder's AppleScript can't add the other tabs. Finder leaves `AXWindows` empty, so windows come from `AXChildren` | `Browsers.swift`, `AX.swift` |
| Arrangements: frames from (style, window count, visible frame, gap, ratio) are pure functions; windows are grouped by display, ordered, and a display is re-tidied only when its set of windows changes. Closes come from `AXUIElementDestroyed` registered on each window | `Arrangements.swift` |
| Adjust Layout: display ↔ mini-map mapping (one scale for every display, centred), drag and resize with snapping and clamping, and the draft merged into the stored scene are pure functions | `MiniMap.swift`, `LayoutEditor.swift` |
| One `AXObserver` per app for `AXWindowCreated`, `AXWindowMiniaturized`, `AXWindowDeminiaturized` and `AXFocusedWindowChanged`. Restore waits on these events instead of polling | `WindowObserver.swift` |

Browser tabs, Arc spaces and Finder folders need the Automation permission for each browser and
Finder, which macOS asks for on the first capture (System Settings › Privacy & Security › Automation). Without
it, those windows are still placed by the other rules and `last-run.json` lists the
browser under `notes`.

## Timing

Starting a restore (hotkey, URL or menu) cancels one still in progress. Restore
waits up to 0.75 s for missing windows of apps that were already running, 6 s for
apps it had to launch, and 3 s after asking an app to reopen documents.
