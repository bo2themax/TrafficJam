# TrafficJam 🚦

Jam the window's real traffic lights into any view you like. A Swift package with a
reusable `TrafficLightsView`, plus a demo app, for the technique iPhone Mirroring uses
for its hover chrome (reverse-engineered from `ScreenContinuityUI.framework`, macOS 27.3):

1. Hide the system titlebar (`fullSizeContentView`, transparent titlebar, and the
   private `-[NSWindow setTitlebarAlphaValue:]`).
2. Move the window's **real** traffic-light buttons (`standardWindowButton(_:)`)
   into our own `NSStackView`.
3. Re-attach the green button's tiling / full-screen hover popover with the private
   `NSStoplightZoomInteraction` + `-[NSView _addInteraction:]`.
4. Slide / fade that view like ordinary content.

## Installation (Swift Package Manager)

In `Package.swift`:

```swift
.package(url: "<this repo's URL>", branch: "main"),
// …
.target(name: "MyApp", dependencies: [.product(name: "TrafficJam", package: "TrafficJam")]),
```

Or in Xcode: **File › Add Package Dependencies…** and enter the repository URL.
Requires macOS 10.15+; the zoom popover needs a macOS with `NSStoplightZoomInteraction`.

```swift
import TrafficJam

let lights = TrafficLightsView()
bar.addSubview(lights)                    // position with Auto Layout
lights.zoomPopoverHost = .lights          // .none / .lights / .zoomButton / .view(bar)
lights.availableWidth = barWidth - 16     // .automatic layout: row if it fits, else column
lights.allowsVerticalLayout = false       // never stack; host must give horizontalSize.width
```

SwiftUI: `TrafficLights()`.

## Package contents

- `Sources/TrafficJam/TrafficLightsView.swift` — the library. A self-contained
  `NSStackView` subclass (plus a `TrafficLights` SwiftUI wrapper) that adopts the
  window's buttons when added to a window. You can still copy this one file into a
  project instead of using the package.
- `Sources/TrafficJamDemo/main.swift` — the demo window that exercises it.

## Build & run

    swift run TrafficJamDemo

Status is shown in the window and printed to stdout whenever it changes.

## What the demo handles

- **Hover glyphs**: the stack answers `_mouseInGroup:` and calls each button's private
  `mouseEnteredOrExited` on hover change (`needsDisplay` alone leaves them stuck).
- **Stale hover**: hover is recomputed from the real mouse position on transitions and
  on a timer, because tracking areas don't fire when the window moves under a still
  mouse (e.g. clicking the green button).
- **Full screen**: AppKit moves the buttons back to its own titlebar; they are
  re-adopted on full-screen / resize / key notifications, with a timer as a safety net.
- **Full-screen bar**: the strip that drops down with the menu bar is suppressed by
  zeroing the titlebar alpha and the `NSToolbarFullScreenWindow`'s alpha (both are
  applied together; not yet determined which one is sufficient).
- **Layout**: on a side bar the buttons form a row when the bar is wide enough and a
  column otherwise; vertical stacking can be disallowed, in which case the bar is
  widened to fit the row.
- **Options**: interaction host view (none / chrome / lights view / zoom button), bar on
  top / bottom / left / right, bar thickness, allow vertical, keep chrome visible,
  glyph handling, full-screen bar.

Private AppKit API throughout — experimentation only, not App Store safe.
