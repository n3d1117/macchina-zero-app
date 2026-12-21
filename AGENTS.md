# Macchina Zero

Native iOS 26+ reader for https://macchinazero.com. UIKit shell, everything visible drawn in Metal.

## Layout

- `App/Sources`: the app
- `MZCore`: fast HTML parsing and markdown generation
- `ZeroKit`: vendored, trimmed copy of https://github.com/OskarGroth/ZeroKit

## Rules

- No SwiftUI, no Auto Layout. Stay in Metal unless the system offers no other way
- Scrolling is a real `UIScrollView` drawn from `UIUpdateLink` at 120 Hz
- Never parse or lay out text on the main thread while scrolling. The app defaults to `MainActor`; mark off-main types `nonisolated`
- Anything tappable needs a `pen.hit` region: it drives taps, highlights, menus and VoiceOver.
- Scale sizes with `Zoom` so Dynamic Type works.
- Light and dark follow the system, unless the header theme picker overrides it, like the site.
- Match the website's look.
- Almost no code comments, unless necessary.
- No extra tooling or fixtures or dependencies

## Commands

```sh
xcodebuild -project MacchinaZero.xcodeproj -scheme MacchinaZero -destination 'platform=iOS Simulator,name=iPhone 17' build
cd MZCore && swift test              # MZ_LIVE=1 also tests against the live site
ZeroKit/Scripts/compile-metallib.sh  # after every shader edit
```
