# Making and editing scenes

## Adding and removing apps, sites and folders

**New Scene** in the menu, or at the bottom of the scene bar's **+** menu, makes an
empty scene: it has no apps until you add them. It isn't switched to, since switching to a scene with no apps
hides every app. **New Scene from Open Windows** still makes one holding every open
window. A scene with no apps captures nothing on **Save Current Layout**: an empty app
list means no apps, never every app.

**New Scene with Apps…** in the menu, or at the bottom of the scene bar's **+** menu, for picking a
scene's apps: a panel in front of
everything, taking the keyboard at once without pulling you out of the app you're in,
lists the running apps with their icons and a checkbox each, under a name field
(**Scene N** until you type one; a name another scene has is refused). Type in **Add
apps, like Figma or Xcode** to find any installed app, running or not (one that isn't
is marked **Not running**; a name that matches nothing shows "No app called …"), and
press Return there to check the best match. Check the apps you use for one kind of
work and press Return (Esc cancels).

With **Lay out a starting desk** (on by default) the scene gets a starting desk on the
main display for the current display setup, laid out like this: one app fills the
screen, two sit side by side, three are one main window with two stacked beside it
(three columns on an ultra-wide display), four a grid; on a portrait display two or
three are rows. A strip at the bottom is left free for the scene bar when the bar is
on that display (its height and 6 pt, at most a third of the screen). Each switch to
the scene keeps those windows clear of the bar as it is then, in case the bar moved
or the Dock changed since, and moves up a window that can't shrink to its place
(like Calculator). Moving one in Adjust Layout, or saving the layout, makes its place
yours, bar or not. Past four, the rest join with no window and wait in the scene bar. Nothing moves yet: when you switch to the scene, apps that aren't
running open and each app's front window goes to its place. Move things afterwards and
the scene remembers, as with any saved layout. Uncheck it to save the checked apps'
open windows where they are now, as **Add App** saves them. Either way, an app with no
window open, or not running, is still in the scene.

**Save Current Layout** keeps every app already in the scene, windows open or not, and
adds any app it finds windows for; **Remove App** is how an app leaves. After it (or a
learned layout, or a Save in **Adjust Layout**), a small card says **‹scene›'s layout
updated** (with "Where you moved things is kept." for a learned layout) and
offers **Keep the Layout from Before**, which puts back what the update
replaced: the saved windows of every display setup, the app list and the arrangement.
The card sits just above the scene bar, or at the top right of the screen when the bar
isn't showing; it never takes the keyboard or focus from the app you're in, so only a
click acts on it, and it goes after 8 seconds (longer while the pointer is over it) or
with its **×**. Learned updates in a row (a drag learned at each pause, each within 8
seconds of the last) keep one card, its time restarting, and go back to before the
first of them. The scene's menu offers the same item while there's something to put
back, and for the last three updates of each scene: each use steps back one more.
Nothing is offered once something else changes the scene's layout or apps. **Settings ›
General › Layouts › Show a card when a layout is updated** turns the card off (the menu
item stays).

**Add App, Site or Folder** in a scene's menu lists, under **Running Apps**, the running
apps that aren't in the scene. Picking
one adds it and saves its open windows for the current display setup; the scene's
other saved windows stay as they were, so nothing else is recaptured. An app added
with no windows open still joins the scene (restore stops hiding it, and doesn't open
it), and stays in it at the next **Save Current Layout**. **Add App by Name…** under
Running Apps opens a search in front that takes typing at once: it finds running apps
and apps installed in /Applications (and its Utilities folder), /System/Applications
and ~/Applications, marking the ones that aren't running; ↑↓ choose, Return or a click
adds one. An app that isn't running joins with no windows saved.

**+** in the scene bar is **Add App, Site or Folder** for the active scene.
Its menu starts with up to five apps to add: under **Suggested**, apps that
[Suggestions](notifications-and-suggestions.md#suggestions) noted for this scene (ones you kept in front while it was
active, or that Apple Intelligence picked it for), most recent first; when there are
none (watching is off by default), under **Recently Used**, running apps with windows on
screen, frontmost first. **Running Apps** lists the other running apps that aren't in the
scene. No app shows twice, none already in the scene, and never Setpiece; Finder and
the system's own apps are never suggested but can be added from Running Apps. Then come
**Add Site…**, **Add Folder…**, **Add Front Browser Tab** and **Add Front Finder Folder**
(see [Sites and folders](#sites-and-folders)), and **New Scene** and **New Scene with
Apps…** at the bottom. **Add App by Name…** under Running Apps searches every
installed app, as in a scene's menu. A suggested or searched-for app that isn't running
joins with no windows saved. The menu is an AppKit pop-up menu, so
it opens even though the bar never takes focus from the app you're in.

**Remove App, Site or Folder** lists the scene's apps, running or not, then its sites and
folders. Picking an app takes it out of the
scene with its saved windows on every display setup (a setup left with no windows is
forgotten), and a sleeping scene won't relaunch it on waking. The app isn't quit; the
next restore hides it like any app outside the scene. Removing a scene's last app
leaves it empty, as a new scene starts.

In the scene bar, right-click an app's icon and choose **Remove from ‹scene›** to do the
same. Icons are for running apps, most recently opened first (leftmost); apps opened
at the same moment, or whose launch time macOS doesn't report, follow in the scene's app
list order. The **+N** menu lists the rest: the least recently opened running apps past
the first eight, and under **Not Running** the scene's quit apps in list order (click one
to open it). Its
**Remove from ‹scene›** submenu removes any of them. An app that's no longer installed
is listed under **Not Running** with a generic app icon, by name if Setpiece still
knows it, else by bundle ID, marked "(not installed)"; its item opens a submenu with
**Remove from ‹scene›**, and it's in the **Remove from ‹scene›** submenu too.

An app icon in the scene bar carries the same red count as its Dock icon (Mail's unread
mail, a chat app's messages): a number up to 999, then "999+" as in the Dock, or whatever else the app
shows, such as "•". In the **+N** menu the count follows the app's name, and a red dot
on **+N** says an app in there has one. macOS has no API for another app's badge, so
Setpiece reads it from the Dock through Accessibility every 2 s while the bar is
showing; a badge can take that long to appear or clear.

As in the Dock, an icon (or the **+N** button) that joins the bar grows in while its
neighbours slide apart, and one that leaves shrinks and fades while they close up.
Switching scenes swaps the row at once, and with Reduce Motion on, icons just appear
and disappear.

Rest the pointer on a scene's tab for a moment (0.4 s, so passing over doesn't flash it)
and a mini-map of that scene comes up just above the bar, over its tab: your displays
to scale, the scene's saved windows for the displays attached now as rounded
rectangles with their app icons, the scene's name and shortcut, and its note if it has
one. Windows saved on a display that isn't attached are left out, and the map says
"No layout saved for these displays" when the scene has none for this setup. Slide
along the tabs and it moves straight to the next one; it goes away when the pointer
leaves the tab and the map, when you switch scenes, and when the bar hides. It's a
small window of its own that never takes the keyboard, so the app you're in stays
active. It follows Settings › General › **Appearance**, and with Reduce Motion on it
just appears, without fading or growing in.

### Where the scene bar shows

Settings › General › Scene Bar › **Show on** picks the display:

- **Main Display** (the default, and where the bar always went): the display with the
  Dock at its bottom edge, else the one with the menu bar.
- **Display with the Pointer**: the bar follows the pointer from display to display. It
  looks once a second (a timer that only runs in this mode, and only compares the
  pointer with the displays' frames), and also right away when you switch Spaces or
  apps; it moves only when the display has changed.
- **A display by name**: kept by its display UUID, so it survives reconnecting and
  rearranging. While it's unplugged the bar shows on the main display (the picker says
  "‹name› (not connected)"), and it goes back as soon as the display is reconnected.

The bar sits at the bottom, as the Dock does, so with the Dock always showing the bar
sits just above it. The first time the bar shows on a display with the Dock at its
bottom and not hiding itself, a small card above the bar asks **Hide the Dock
automatically?**: it turns on "Automatically hide and show the Dock", and says you can
change it back in System Settings › Desktop & Dock. **Hide the Dock** turns it on,
**Not Now** asks again next launch, and **Don't Ask Again** is remembered
(`dockOfferDeclined`). The card never takes the keyboard, so only a click answers it, and
the Dock is never changed without one. A Dock on the left or right, one that already
hides, or a bar on another display gets no card. **Hide the Dock automatically** in
Settings shows the Dock's current setting and changes it either way.

Setpiece reads the Dock's position and auto-hide from its preferences
(`com.apple.dock` `orientation`, `autohide`) and changes it through System Events
(`set autohide of dock preferences`), which applies it with the Dock's own slide and
leaves the Dock running, unlike `defaults write` plus `killall Dock`. The first time,
macOS asks to let Setpiece control System Events; if that's refused or fails, a
notice (or a line under the Settings toggle) says so and how to allow it in System
Settings › Privacy & Security › Automation, or to change it in Desktop & Dock yourself.

### Sites and folders

A scene can also hold sites and folders. They wait in the scene
bar after the app icons, behind a thin divider, in the order you added them; one click
opens a site in your default browser or a folder in Finder. Restoring the scene never
opens them (for things to open on the way in, see [Open items](scene-options.md#open-items)). Add them
from **Add App, Site or Folder** in the scene's menu (under **Sites and Folders**) or
from **+** in the scene bar:

- **Add Site…** asks for an address in a small panel that comes up in front and takes
  your typing straight away (Return adds, Esc cancels). "figma.com" becomes
  `https://figma.com`; only http and https addresses are taken.
- **Add Folder…** opens a folder picker (several folders at once are fine).
- **Add Front Browser Tab** pins the page showing in the frontmost Safari, Chrome,
  Brave, Edge or Arc window. **Add Front Finder Folder** pins the folder the front
  Finder window shows. Both read the app over AppleScript, so the first time macOS asks
  for the Automation permission; if it's off, or there's nothing to read, a notice says
  why (with **Open Settings** for the permission) instead of nothing happening. Front
  Browser Tab is off while no supported browser is running.
- **Drop** a folder from Finder, or a link from a browser, on the scene bar: it's added
  to the active scene. A dropped file that isn't a folder is refused.

Adding a site also records its domain in the scene's `sites`, so
[suggestions](notifications-and-suggestions.md#suggestions) treat the site as part of the scene. Removing the site takes
the domain out again unless another of the scene's pinned sites is on the same domain.

A folder shows its Finder icon. A site shows an icon drawn on your Mac: a coloured tile
with the domain's first letter and your default browser's icon in the corner.
Setpiece never downloads favicons, so pinning a site doesn't contact it. The
tooltip is the folder's path or the site's address.

### Browser profile per scene

A scene can keep to a browser profile:
a Work scene to Chrome's Work profile, say. Each installed Chrome, Brave or Edge
with more than one profile gets a **‹Browser› Profile** submenu in the scene's menu,
listing the profiles its own profile menu shows (read from its `Local State`), plus
**Any Profile**, with a checkmark on the scene's choice. Then:

- the scene's pinned sites, and the links among its [open items](scene-options.md#open-items), open in
  that profile: in the default browser's profile when the scene names one, otherwise
  in the first browser (Chrome, Brave, Edge) it names one for;
- restore opens a missing window that was saved without a profile in it. A window
  saved in a profile still reopens in its own;
- switching in brings that profile's windows out:
  its minimized windows come back, and the browser's windows on other
  profiles are minimized, never closed. The scene's saved windows come back "whatever
  their profile", so they're never minimized. A window whose profile can't be told from
  its title is left alone. When no window is on the profile, one opens on it,
  in the background so the scene's front app
  keeps focus. Like Finder's tidy, this happens only when the browser is one of the
  scene's apps (or Never Hidden) and not under Leave Alone, and a browser that isn't
  running isn't started for it.

A profile that's been deleted stays ticked so it can be seen and cleared ("‹Browser› has
no profile called ‹dir› now. Pick another, or Any Profile."), and links open as usual
meanwhile. Safari isn't covered: its profiles are listed only in a database inside
Safari's own container (readable only with Full Disk Access), and neither its
AppleScript nor `open` can tell a window's profile or open a page in one.

**Dia Profile.** When Dia is installed, each scene's menu also has a **Dia Profile**
submenu: **Any Profile**, then Dia's profiles, read over AppleScript (Dia 1.7 or later)
only when the submenu is built, only while Dia is running, and kept for 30 seconds, as
Arc's spaces are. Switching into the scene switches Dia's front window to that profile,
under the same rules as the profile windows above (Dia isn't started for it, and with no
Dia window open nothing changes). A pinned site from the bar opens as a new tab in that
profile when Dia is the default browser and is running; otherwise it opens as usual. A
profile is kept by its name; one that's gone or renamed stays ticked ("Dia has no
profile called ‹name› now. Pick another, or Any Profile."). Dia's tabs aren't saved or
restored: its AppleScript gives windows no bounds and has no way to open a window.

**Arc Space.** When Arc is installed, each scene's menu also has an **Arc Space**
submenu: **Any Space**, then Arc's spaces. They're read over AppleScript (two Apple
Events) only when the submenu is built, only while Arc is running, and kept for 30
seconds, so a menu with many scenes asks Arc once. Switching into the scene shows that
space in Arc's front window (one opens if Arc has none), under the same rules as the
profile windows above. A pinned site from the bar opens as a new tab in that space when
Arc is the default browser and is running; otherwise it opens as usual. Open-item links
aren't scripted: they go wherever Arc puts links. A space is kept by id and title, so a
space made again under the same name is still found; a space that's gone stays ticked
("Arc has no space called ‹title› now. Pick another, or Any Space.").

If a folder is no longer where it was, its icon is dimmed with a question mark and the
tooltip says so. Clicking it asks where it is now ("‹folder› isn't where it was. Choose
where it is now, or right-click it in the dock to remove it from ‹scene›."); the folder
you choose takes its place in the row.

Right-click a site or folder and choose **Remove from ‹scene›** to take it out, or use
**Remove App, Site or Folder**.

App icons and pins have separate caps: up to eight running apps, then up to six sites
and folders. Pinning never pushes an app into **+N**, and opening apps never pushes a pin
out. Pins past the sixth are listed in the **+N** menu under **Sites and Folders**, which
sits at the end of the row, and can be removed from its **Remove from ‹scene›** submenu.

Clicking a pinned folder brings forward a Finder window that already shows it
(un-minimizing it if need be) instead of opening a second one; otherwise Finder opens
it. Only a window whose front tab is the folder counts, since bringing a window forward
doesn't switch its tab. Either way the window is the scene's: switching to another
scene minimizes it, and switching back brings it back (see
[Finder windows of other scenes](switching.md#other-apps-exit-policy)).

A dot under a pinned folder shows it's open in Finder. It's as of
the last time Setpiece read Finder's windows anyway: switching scenes (when Finder
is tidied, so not under Leave Alone) and clicking a pinned folder. Finder isn't polled,
so a window you close keeps its dot until the next of those.

## Icon and colour

Each scene's menu in the menu bar has an **Icon** submenu (one of 20 SF Symbols, or
**None** for the name's initial) and a **Colour** submenu: **None** or one of red,
orange, yellow, green, mint, teal, blue, indigo, purple, pink, brown and grey, each
with a swatch and a checkmark on the current one. The colours are the system's, so they
follow light and dark mode. A coloured scene's tab in the scene bar and its tile in the
⌃Tab switcher are filled with its colour when active or selected (with dark text on the
lighter colours: orange, yellow, green, mint), and otherwise show the icon in the colour
on a light wash of it. In the menu the scene's icon is drawn in its colour, or a dot of
it when it has no icon. A scene with no colour looks as it always has, in the accent colour.

## Deleting a scene

Right-click any scene's tab in the scene bar, active or not, and choose
**Delete ‹scene›…**; the scene's menu in the menu bar has the same item. It asks
first ("Delete ‹scene›? Your apps and windows stay as they are. Only the scene is
removed."), since the scene's saved layouts go with it. The question shows in front of
every window and takes the keyboard straight away: **Return** deletes, **Esc** cancels,
and clicking anywhere else cancels too. The app you're in stays active throughout.
Deleting removes only the scene: no app is quit or hidden.

Deleting the active scene leaves no scene active: the bar highlights its first tab, and
⌃⌥Z still goes back to the scene you were in before. Deleting that previous scene
clears it, so **Previous Scene** is off until you switch again. Notifications held for
the deleted scene are dropped (one also held for another scene still waits there). The
default ⌃⌥1–9 keys follow the menu, so the scenes after it move up a key; a key you
recorded for a scene stays with that scene. Its schedule, display trigger and note go
with it, as they're part of the scene.
