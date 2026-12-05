# Automation: URLs, Shortcuts and Siri

## Shortcuts and Siri

Setpiece's actions are in the Shortcuts app: **Switch to Scene**, **Switch to
Previous Scene**, **Sleep Scene** (leave the scene empty for the current one; an
optional note shows when you come back), **Open Scene Switcher** (Tab or the arrow
keys move, Return or a click switches, Esc cancels) and **Get Current Scene**, which
hands the scene to later actions. Siri and Spotlight know "Switch to ‹scene› in
Setpiece", "Go back to my last scene in Setpiece", "Sleep ‹scene› in
Setpiece" and "Open the Setpiece switcher".

## URL scheme

```sh
open 'setpiece://capture?name=Coding'   # save Coding's apps' windows; if there's no "Coding", make it from every open window
open 'setpiece://restore?name=Coding'
open 'setpiece://previous'              # same as ⌃⌥Z
open 'setpiece://sleep?name=Coding'     # countdown, then quit its apps; restore wakes it
open 'setpiece://cancel'                # call off a sleep (or Quit policy) countdown
open 'setpiece://exit?name=Coding&policy=quit'      # other apps on switching in: hide, quit, leave, or default
open 'setpiece://note?name=Coding&text=Pick%20up%20at%20step%203'   # empty text clears it
open 'setpiece://sleep?name=Coding&note=Back%20after%20lunch'
open 'setpiece://wallpaper?name=Coding'            # Use Current Wallpaper
open 'setpiece://shortcut?name=Coding&shortcut=Deep%20Work'   # run on the way in (empty clears)
open 'setpiece://wallpaper?name=Coding&change=0'   # stop switching wallpaper (1 starts again)
open 'setpiece://openitems?name=Coding&add=~/Notes.md'   # open on the first switch each day; remove=…, clear=1
open 'setpiece://notifications?hold=1'             # hold other scenes' notifications (0 stops)
open 'setpiece://tour'                             # replay the first-run tour
cat ~/Library/Application\ Support/Setpiece/last-run.json   # what was captured, or each window's before/target/after and match rule
```

Any app, script or web page can open these links, so by default they quit nothing.
With **Let links quit apps** off (Settings › General › Links, the default), a `sleep`
link saves the scene and marks it asleep but hides its apps instead of quitting them
(no countdown), and a switch from a link (`restore`, `previous`, `schedule-fired`,
`display-changed`) into a scene set to Quit hides the other scenes' apps instead.
The menu bar status and `last-run.json` (`notes`, and `sleep.leftRunning`) say
the apps were left running and where to turn the switch on
(`defaults write dev.layoutkeeper.LayoutKeeper linksMayQuitApps -bool YES` works too).
Setpiece's own menu, scene bar, hotkeys and switcher, a scene's schedule and
display trigger, and the Shortcuts actions (Switch to Scene, Sleep Scene…) aren't
links and always quit as asked; a shortcut that opens a `setpiece://` URL is a link.
