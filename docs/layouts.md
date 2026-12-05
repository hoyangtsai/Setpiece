# Layouts

## Arrangements

**Arrangement** in a scene's menu lays the scene's windows out by style instead of at
their saved frames, on every display: **Main & Stack** (the main window on the left at
60% of the width, the rest stacked on the right), **Columns**, **Center Stage** (the
main window centred at 60%, the others down the left and right sides in turn) and
**Quarters** (two rows filled column by column: three windows are a left half and two
right quarters, five or more add columns). Windows sit 8 pt apart and 8 pt in from the
display's visible edges. Tiles never go under 240 × 160 pt; with more windows than fit,
they overlap evenly instead. **None** restores saved frames as before.

Restoring an arranged scene matches windows as usual, then arranges them on their saved
display, together with the scene's other windows already there. The order is the saved
layout's, left to right, with the saved front app's window as the main one. From then on,
while the scene is active, a window of one of its apps opening, closing, minimizing or
coming back from the Dock, or its app hiding, unhiding or quitting, re-tidies that
display 0.4 s after things go quiet (at most 1.5 s into a burst). Windows keep their
slots; new ones go last, and in Main & Stack and Center Stage the window in front
becomes the main one. Only the scene's apps' windows move. A window you move or resize
by hand stays where you put it until the next open or close on its display; one dragged
to another display joins that display's arrangement then. **Tidy Now** re-arranges the
active scene. Setting an arrangement on the active scene applies it at once; on another
scene, its next restore does. `last-run.json` lists each display under `arranged` (on
restore under `restore.arranged`, each window's slot in `restore.windows[].arranged`);
automatic tidies write it with `"action": "tidy"`.

```sh
open 'setpiece://arrange?name=Coding&style=main-stack'   # or columns, center, quarters, none
open 'setpiece://arrange?name=Coding&style=center&ratio=0.7&gap=12'   # ratio 0.2–0.8, gap 0–64 pt
```

## Learning layouts

**Learn layouts as I move windows** in Settings › General (off by default; `learnLayouts`)
keeps the active scene's saved layout up to date as you work. When
you move or resize a window of an app in the active scene, Setpiece waits until
windows have been still for 2 s (so a drag saves once), reads that app's windows again
and saves them into the scene's layout for the current display setup, in place of the
ones saved for it. The status line says "Learned Work's layout"; nothing else shows.

- Only the active scene's apps are learned (an empty app list is none), and nothing is
  learned with no active scene or while it's asleep.
- Other apps' saved windows stay, even when they're hidden or closed right now; so do
  other display setups' layouts and the saved front app. An app whose windows are all
  minimized, full screen or on another Space keeps its saved windows. A browser window
  whose tabs couldn't be read again keeps its saved tabs.
- On a display setup with no layout yet, the first move saves every app of the scene.
- Setpiece's own moves don't count: moves during a restore or an arrangement (Tidy
  Now, automatic tidying), and for 2 s after, are ignored.

Turning it off stops watching moves at once; turning it on (in Settings or with
`defaults write dev.layoutkeeper.LayoutKeeper learnLayouts -bool YES`) starts at once.

## Adjust Layout

**Adjust Layout…** in a scene's menu (or `setpiece://adjust?name=…`) opens a window
with a mini-map of the attached displays, to scale and placed as in System Settings ›
Displays, with the menu bar strip shaded. Each window the scene saved for this display
setup is a rectangle with its app's icon and name (hover for the window title). Pick an
arrangement at the top and the map shows its slots instead, numbered from the main
window and filled as a restore would fill them; **Main width** (Main & Stack and Center
Stage) and **Gap** update the preview as they move. With **None (Saved Frames)**, drag a
window to move it and drag the handles of the selected one to resize it. Edges snap to
the display's edges and middle (a moved window's centre snaps to the middle too), within
6 points of the map; hold ⌥ to place freely. Windows stay on their display, inside its
visible area, and no smaller than 120 × 80 pt. A display setup with no saved layout has
nothing to drag; its arrangement preview uses one window per app.

**Save** writes the scene and closes the window; **Cancel**, or closing the window, drops
the changes; **Revert** goes back to the scene as last saved. Only this display setup's
saved frames change, and only if you moved something, so a layout captured meanwhile or
a note left meanwhile isn't overwritten. Saving never moves a window, not even on the
active scene (an arranged active scene re-tidies at its next window opening or closing,
as it always does). **Apply Now**, there only for the active scene, saves and then lays
the windows out: Tidy Now for an arrangement, a restore of the scene for saved frames.
The editor doesn't need Accessibility access.

```sh
open 'setpiece://adjust?name=Coding'   # opens Adjust Layout; last-run.json says so, or "no scene named …"
```
