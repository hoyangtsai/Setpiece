# Per-scene options

Each of these lives in a scene's menu in the menu bar.

## Sleep and wake

**Sleep…** in a scene's menu (or `setpiece://sleep?name=…`) shows a 5-second
countdown; Cancel, Esc or `setpiece://cancel` calls it off and nothing quits.
At zero, Setpiece records the scene's open windows, browser tabs and documents
and roughly how much memory its apps use, then asks those apps to quit. An app with
unsaved changes can refuse, and is listed as still open. Setpiece itself never
quits, nor, when sleeping a scene other than the active one, apps the active scene
also uses. Restoring a sleeping scene wakes it: its apps relaunch, even ones that had
no window, and what was open at sleep comes back. The scene bar marks a sleeping
scene with a moon. `last-run.json` reports each sleep under `sleep`.

## Wallpaper

Capturing a scene also saves each display's wallpaper (by display UUID, with its
scaling and fill color); **Use Current Wallpaper** in the scene's menu saves only
that. Restoring switches each attached display whose saved picture isn't showing,
on the current Space, as System Settings does. Displays with nothing saved keep
their wallpaper. **Change Wallpaper** turns this off for a scene. macOS's own aerial
and dynamic wallpapers can't be saved: macOS reports a still stand-in for them, and
setting that back would replace the moving wallpaper, so capture skips them and says
so under `notes`. Pick a picture in System Settings › Wallpaper to save one.

## On the way in

**On the Way In** in a scene's menu picks one of your Shortcuts (turn on a Focus,
Dark Mode, start a playlist) to run when you come into the scene: switching from
another scene or waking it, not re-tidying the one you're in. It runs with the
`shortcuts` command that ships with macOS, alongside the restore. Restore waits up
to 15 s for it before writing `last-run.json`, where `shortcut` has its exit code,
time and any error; a longer Shortcut keeps running. **Refresh Shortcuts List**
picks up Shortcuts made since Setpiece started.

## Open items

**Open Items** in a scene's menu lists files, folders and links the scene opens the
first time you come into it each day: **Add Files…**, **Add
Link…**, **Remove** under each item, and **Clear**. **Add Link…** asks in a small
panel that comes to the front and takes your typing straight away (Return adds, Esc
cancels); something that isn't a link or path shows why under the field, and the panel
stays open. Coming in means what it does for
the Shortcut: switching from another scene or waking it, not re-tidying the one you're
in. "Each day" is the local calendar day, so a scene opened at 23:50 opens its items
again at 00:10, and once per day in whatever time zone the Mac is in now. They open
with `NSWorkspace` after the windows are placed and other apps hidden, without taking
focus from the scene's front app; an app that opens one is unhidden. A file that no
longer exists is skipped and listed under `notes`. `last-run.json` has
`restore.openItems`: what `opened`, what was `missing` or `failed`, or why it
`skipped` ("already opened today").

```sh
open 'setpiece://openitems?name=Work&add=~/Documents/Plan.pdf&add=https://example.com/board'
open 'setpiece://openitems?name=Work&remove=https://example.com/board'
open 'setpiece://openitems?name=Work&clear=1'
```

Percent-encode a link that has its own `?` or `&` in it.

## Display triggers

**Start When** in a scene's menu restores the scene when a display connects or
disconnects: plug in the desk display and Work comes up, unplug it and Laptop does.
Displays are saved by UUID, so the trigger survives renames and a display that's
unplugged still shows in the menu. Setpiece waits 1.5 s for the display change to
settle, then compares which displays are attached, so resolution, arrangement and
mirroring changes don't fire anything. One change switches to one scene, the first in
menu order; setting a trigger takes the same display and direction off any other
scene. A triggered restore records why in `last-run.json` (`"trigger": "display
connected: Studio Display"`).

```sh
open 'setpiece://trigger?name=Work&display=Studio%20Display&on=connect'   # or on=disconnect, on=off; display= takes a UUID too
open 'setpiece://display-changed?connected=<display UUID>'                 # acts as if it connected, for checking
```

## Schedule

**Schedule** in a scene's menu, next to Start When, restores the scene each week on the
days you tick at a time of day: Work at 09:00 on weekdays, Weekend at 10:00 on Saturday
and Sunday. A scene can have a schedule and a display trigger. The time is wall-clock
time where the Mac is: 09:00 stays 09:00 across daylight-saving changes and after moving
time zones. A time skipped when clocks go forward (02:30) fires at 03:00, and one that
happens twice when they go back fires the first time. Missed times don't fire late: if
the Mac was asleep or Setpiece wasn't running, nothing happens until the next one.
The timer is set again on wake, when the clock or time zone changes, and whenever a
scene changes. When several scenes are due the same minute, the first in menu order
starts. A scheduled restore records why in `last-run.json` (`"trigger": "schedule:
Weekdays at 09:00"`).

```sh
open 'setpiece://schedule?name=Work&days=mon,tue,wed,thu,fri&time=09:00'   # days= also takes weekdays, weekends, daily
open 'setpiece://schedule?name=Work&days=off'                              # no schedule
open 'setpiece://schedule-fired?name=Work'                                 # runs Work's schedule now, for checking
open 'setpiece://schedule-fired?at=2026-11-30T09:00'                       # as if that local minute came
```

## Notes

**Leave a Note…** in a scene's menu writes a note for when you come back; **Sleep with
Note…** does that and starts the sleep countdown. Switching into a scene that has a
note (from another scene, or by waking it) shows it in a card at the top right:
**Done** clears it, **Keep** closes the card and the note shows again next time. The
card closes by itself after a minute, keeping the note. Restoring the scene you're
already in doesn't show it again. Hovering the scene's tab in the scene bar shows the note
too, above its mini-map.
