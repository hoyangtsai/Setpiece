# Development

## Build and test

```sh
xcodegen generate          # project.yml is the source of truth; the .xcodeproj is generated
open Setpiece.xcodeproj
xcodebuild -scheme Setpiece -destination 'platform=macOS' test
```

The tests run inside the app (it's their host), so the app's launch code runs too. While
it's hosting tests, Setpiece keeps its files (scenes, suggestions, held notifications,
`last-run.json`) in a new `Setpiece-TestHost-…` folder in the temporary directory for
each run, never in `~/Library/Application Support/LayoutKeeper`, so a test run starts with
no scenes and leaves yours alone. macOS clears old temporary folders by itself. Its
settings (the active scene, Hide Other Apps, shortcuts…) go to a separate defaults suite,
`dev.layoutkeeper.LayoutKeeper.TestHost`, emptied at each launch, never to
`dev.layoutkeeper.LayoutKeeper`, so a test run starts from default settings and leaves
yours alone.

The app is signed with an "Apple Development" certificate so its Accessibility grant
survives rebuilds; ad-hoc builds were not honored by macOS at all. Pass your team on the
command line instead of committing it:

```sh
TEAM=$(security find-certificate -c "Apple Development" -p | openssl x509 -noout -subject | sed -nE 's/.*OU ?= ?([A-Z0-9]{10}).*/\1/p')
xcodebuild -scheme Setpiece -derivedDataPath build DEVELOPMENT_TEAM="$TEAM" build
```

## Shortcuts with several builds

When several Setpiece builds with the same bundle ID are registered, Shortcuts
uses the one with the highest build number (`CFBundleVersion` in `project.yml`).

## Internals

See [How restore works](how-restore-works.md) for the restore rules and which file has each.
