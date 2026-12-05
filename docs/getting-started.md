# Getting started

## Permissions

On first run, choose **Grant Accessibility Access…** in the menu, or add the app in
System Settings › Privacy & Security › Accessibility. It isn't sandboxed because
controlling other apps' windows doesn't work in the sandbox.

## Tour

On first run a short tour opens (`Onboarding.swift`): what a scene is; allowing
Accessibility (the page shows whether it's on and updates within a second of the
grant); making the first scene with **New Scene from Open Windows**; switching, with
the keys actually in use from Settings › Shortcuts (⌃Tab switcher, ⌃⌥Z previous scene
and ⌃⌥1 … by default); and where the rest is: Settings and each scene's menu (sleep,
notes, schedule, display trigger, arrangement, Adjust Layout). **Back**, **Next**,
**Skip Tour** and **Done** move through it.

Done, Skip Tour or closing the window sets `onboardingCompleted` in the defaults, and
it doesn't open by itself again. Anyone who already has scenes when this version first
launches (people who used Setpiece before the tour existed) never gets it at launch:
it's marked done for them straight away, so it stays away even if they later delete
every scene. Replay it any time with **Show Tour…** in the menu bar menu, the
**Show Tour…** button in Settings › General, or `open 'setpiece://tour'`.
`defaults delete dev.layoutkeeper.LayoutKeeper onboardingCompleted` brings back the
first-run behavior (it opens at the next launch if there are no scenes).
