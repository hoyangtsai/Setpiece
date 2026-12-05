# Holding notifications and suggestions

## Holding notifications

**Hold Other Scenes' Notifications** in the menu (off by default) keeps notifications
from another scene's apps out of the scene you're in. When a banner comes in from an
app that's in some scene (listed, or with a saved window) but not in the active one,
Setpiece closes it and keeps its app, title and text. Switching into that scene
shows what was held in a card at the top right, under the note card if there is one.
Click a row to open its app; **Done** or a minute closes the card. Apps in no scene,
apps in the active scene and Setpiece itself always come through, and so does
everything while no scene is active. A notification from an app in two other scenes
waits in both and shows in whichever you switch to first. Each scene keeps its newest
30; anything older than a week is dropped. Held notifications are saved to
`held-notifications.json` next to the scenes, so quitting Setpiece doesn't lose
them. `last-run.json` reports them under `notifications`: what a restore `shown`,
what's `held` by scene, and counts since launch.

```sh
open 'setpiece://notifications?hold=1'   # start holding (0 stops); without hold= it only reports
```

macOS has no API for this, so it works through Accessibility on Notification Center
(`BannerWatch.swift`): an `AXObserver` on its process plus a look every 2 s finds
elements with the `AXNotificationCenterBanner` or `…Alert` subrole, reads their
description and texts, and performs their **Close** action, never AXPress, which would
open the notification. Limits:

- The banner can show for a moment, and its sound still plays, before it's closed.
- Closing clears it from Notification Center too: the held copy in Setpiece is
  text only, so clicking it opens the app, not the message.
- The app is recognized by the name the banner starts with, matched against the
  scene apps' names. Banners from an app whose name doesn't match aren't held.
- Grouped banners (`…Stack`) are never closed, since that would clear other apps'
  notifications along with them; only single banners and alerts are held.
- Whenever it might be looking at the open Notification Center list rather than banners
  arriving (Notification Center is frontmost, its widgets are showing, or more than 3
  new items appear at once), nothing is held. Banners already up when holding starts
  are left alone.
- It depends on how Notification Center lays out its Accessibility tree, which macOS
  updates can change; if that happens, banners simply come through.

## Suggestions

**Suggest Scenes for New Apps** in the menu (off by default) watches the app you start
using: one that stays in front for 3 s. If it's in no scene, Setpiece asks Apple
Intelligence's on-device model which scene it fits, given each scene's name and the
apps and sites in it, and a card at the top right asks "Add Figma to Design?". If it's
in exactly one scene that isn't the active one, the card asks "Switch to Design?"
instead (that needs no model). **Add** puts the app in the scene with its open windows,
as **Add App, Site or Folder** in the scene's menu does; **Switch**
restores it; **Not Now** (or leaving the card for 45 s) waits a day before asking about
that app again; **Never** never asks about it again. At most one card shows every 10
minutes, and an app the model finds no scene for isn't asked about for a day. Answers
are kept in `suggestions.json` next to `scenes.json`; **Forget Never and Not Now
Answers** clears them (but not the apps noted for the scene bar's **+**). While watching,
an app that stays in front while a scene is active, and isn't in it, is noted for that
scene (and so is an app Apple Intelligence picks a scene for), and **+** in the scene
bar suggests it for 30 days, up to 20 per scene. Finder, Setpiece and the system's own apps are never
suggested, and a browser that's in a scene is left to its sites.

**Include Browser Sites** also reads the site in the front tab of Safari, Chrome, Brave
or Edge, when the browser comes forward and once a minute while it stays in front,
over the same AppleScript as tab capture (Chrome's incognito windows are never read).
Sites are kept by domain (`figma.com`, which covers `app.figma.com`) in the scene's
`sites`; a scene's saved tabs count too.

Privacy: the model is Apple's Foundation Models framework running on this Mac. The
prompt (scene names, app names, domains) and the answer never leave it, and nothing
else is sent anywhere. Without Apple Intelligence (macOS before 26, a Mac that can't
run it, turned off in System Settings › Apple Intelligence & Siri, or its model still
downloading) the menu says why and new apps get no suggestions.

```sh
open 'setpiece://watch?on=1&sites=1'               # on=0 stops; reports whether Apple Intelligence can answer
open 'setpiece://suggest?app=com.figma.Desktop'    # ask now, ignoring Never and the rate limit; &card=0 skips the card
open 'setpiece://suggest?site=https://www.figma.com/files'
```

`last-run.json` reports `watch`, or under `suggestion` the decision, the model's raw
answer, the scene and the card's question.
