# Developing Compiz Ultron

How the app works and how to work on it. For what it does and how to install it, see the
[README](../README.md).

## Why it works this way

macOS has no public (or usable private) API to hook into WindowServer's own
compositing the way GNOME Shell extensions can. So Compiz Ultron doesn't modify the
real close/open animation — it **simulates** it: it watches window lifecycle
events system-wide via the Accessibility API, grabs a screenshot of the
window via ScreenCaptureKit, and plays a GPU shader effect over an overlay
window placed exactly where the real window is/was. Visually it reads the
same; it's just not the literal compositor pipeline.

### Known limitations

- A few ms of latency between the real close and the overlay appearing.
- Apps with non-standard window chrome (some Electron apps, games) may not
  be observed correctly through Accessibility.
- The close effect uses a picture of the window from before it closed, since
  the real window is already gone by the time the destroy notification
  arrives. One is taken when a window opens, comes to the front or is
  resized, and when its close button is pressed; never on a timer, which
  had macOS list the app as recording the screen all day. So a window closed
  any other way (⌘W, say) is shown as it looked at the last of those.
- The adjust effects (`WobblyWindow`: wobbly/glide maximize/minimize, and
  wobbly dragging) fully apply only to windows Compiz Ultron itself creates
  (Preferences and About). Other apps' windows get most of it
  (`ForeignWobble`; see [WOBBLY.md](WOBBLY.md)): a press on a title bar captures
  the window and what's behind it straight away, an event tap holds the
  real window still during a drag or a title-bar double-click zoom, the
  capture of what's behind it covers it, and it's moved or resized to where
  the wobble ends. Overriding `zoom(_:)`/`miniaturize(_:)`/`sendEvent(_:)`
  only works for a window class we own. There's no Accessibility-level hook
  for intercepting another app's zoom/miniaturize or drag the way
  window-created/destroyed can be observed. Minimize also has no
  real Dock tile to shrink toward (Compiz Ultron has no Dock icon), so it
  approximates the target as a small rect at the bottom-center of the
  screen and just hides the window — reopen via the status-bar menu.

## Build & run

The project builds with just the Xcode Command Line Tools; full Xcode isn't needed. It uses
Swift Package Manager's "native" build system and compiles the Metal shaders **at runtime**
from an embedded source string rather than as an offline `.metallib` (the offline
`metal`/`metallib` compiler ships only with Xcode.app).

```sh
./Scripts/build_app.sh   # builds + assembles + ad-hoc signs Compiz Ultron.app
open "Compiz Ultron.app"
```

Or just `swift build --build-system native -c release` to iterate on the binary directly
without re-bundling.

The app is only ad-hoc signed, so its signature changes with every build and macOS may ask for
Accessibility and Screen Recording again. If effects stop after a rebuild although both are
switched on, remove Compiz Ultron from the two lists in *System Settings → Privacy & Security*
and add it again.

## Project layout

```
LICENSE                           GPL-3.0, for the whole app
THIRD_PARTY_NOTICES.md            whose code and images the app uses, and their notices
Package.swift
Sources/CompizUltron/
  main.swift                     entry point
  AppDelegate.swift               permission flow + startup
  WindowWatcher.swift             AX observers, window lifecycle, screenshot cache
  WindowCapture.swift             window + backdrop capture (ScreenCaptureKit), own-window capture
  AccessibilityBridge.swift       AXUIElement -> CGWindowID (private API), frame/pid helpers
  Geometry.swift                  AX (top-left origin) <-> AppKit (bottom-left origin) frame conversion
  PermissionsManager.swift        Accessibility / Screen Recording permission handling
  StatusBar/StatusBarController.swift   menu bar icon, and opening and closing its menu
  StatusBar/StatusMenuViewController.swift   what's in the menu: switch, effect pickers, commands
  StatusBar/StatusIcon.swift             the flame in colour
  About/AboutWindowController.swift      version, update check, licence and credits
  About/UpdateChecker.swift              asks GitHub for the latest release, only when the user does
  Preferences/Settings.swift             UserDefaults-backed settings
  Preferences/PreferencesWindowController.swift   plain AppKit prefs panel (Close/Open/Adjust/Focus tabs)
  Preferences/EffectSettingsView.swift            the picked effect's sliders, colour wells and pop-ups
  Effects/EffectType.swift        close/open/adjust effect enums
  Effects/ShaderSource.swift      embedded Metal Shading Language source
  Effects/MetalContext.swift      device + runtime-compiled shader library
  Effects/EffectUniforms.swift    Swift/Metal-matching uniform struct
  Effects/EffectPlayer.swift      plays the chosen open/close effect with its renderer
  Effects/EffectParameters.swift  each effect's adjustments (Compiz-style options) and their defaults
  Effects/EffectRenderer.swift    MTKViewDelegate driving one shader effect's animation
  Effects/OverlayWindow.swift     borderless click-through window hosting a shader effect
  Effects/MeshAnimations.swift    geometric (Compiz-style) open/close effects as 3D point functions
  Effects/MeshEffectOverlay.swift draws a mesh effect with perspective, shading and depth
  Effects/ParticleBurnOverlay.swift  Compiz particle effects: Burn (animationaddon), Bonanza (animationplus)
  Effects/BMWEffect.swift         catalogue of the Burn-My-Windows ports and their exact settings
  Effects/BMWShaderSource.swift   Burn-My-Windows shaders translated to Metal (generated, GPL-3.0)
  Effects/MatrixFont.swift        letter atlas for Matrix (drawn at runtime, same layout as Burn-My-Windows')
  Effects/CompizEffect.swift      catalogue of the Compiz ports and their exact Compiz options
  Effects/CompizMeshEffects.swift Compiz grid-model effects (core, animationsim, animationjc)
  Effects/PolygonEffects.swift    port of Compiz's polygon engine and the effects built on it
  Effects/Easing.swift            cubic easing curves
  Effects/ForeignWobble.swift     wobbly for other apps' windows: covers and holds the real window, then moves it
  Effects/LiveBackdrop.swift      what's behind a wobbling window, kept up to date
  Effects/OpenCover.swift         covers a window that's just opened until its open effect starts
  Effects/EffectWindowController.swift  open/close effects for the app's own windows (Preferences, About)
  Effects/WobblyWindow.swift      NSWindow subclass: adjust effects for zoom/miniaturize + wobbly drag
  Effects/WobblyMesh.swift        Compiz-style spring-mass model drawn as a Bézier-patch mesh
Resources/Info.plist              app bundle Info.plist (LSUIElement = true)
Resources/AppIcon.icns            app icon, drawn by Scripts/make_icon.swift
Resources/BMW/                    Burn-My-Windows' own images (shards, dust, brush)
Scripts/build_app.sh              build + bundle + ad-hoc codesign
Scripts/make_release.sh           packs the app as a disk image and a zip for a release
Scripts/make_icon.swift           draws the app icon (only needed after changing it)
Scripts/bmw_translate.py          turns Burn-My-Windows' shaders into BMWShaderSource.swift
Scripts/shot.sh                   self-screenshot helper, see Docs/EFFECT_DEVELOPMENT.md
Docs/EFFECTS.md                   every effect with a clip and its settings
Docs/EFFECT_DEVELOPMENT.md        shader + testing lessons for building new effects
Docs/INCINERATE.md                how the Incinerate close effect was matched to its reference
Docs/COMPIZ_EFFECTS.md            the Compiz ports: sources, renderers, and where they differ
Docs/BURN_MY_WINDOWS.md           the Burn-My-Windows ports: translation, hand fixes, where they differ
Docs/RETROSPECTIVE.md             what we'd do differently if we rebuilt the project from scratch
Docs/WOBBLY.md                    how the wobbly adjust effect's physics was built
Docs/media/                       the README's screenshots and clips
```

## Adding a new effect

1. Write how it looks, in one of two ways:
   - a **shader** effect (recolours or dissolves pixels): add a
     `fragment float4 myEffectFragment(...)` function to
     `Effects/ShaderSource.swift`, following the existing ones. Read the
     captured texture, use `u.progress` (0→1) and `u.seed` to drive the
     look, and return **premultiplied** colour (`rgb * alpha, alpha`).
   - a **mesh** effect (moves, folds or turns the window as a shape): add a
     case to `MeshEffect` in `Effects/MeshAnimations.swift` that says where
     each window point goes at each moment.
2. Add a case to `CloseEffect` or `OpenEffect` in `Effects/EffectType.swift`
   with its `look` (`.shader(name, padding:)` or `.mesh(...)`).
3. List its adjustments (duration first) in `Effects/EffectParameters.swift`.
4. It automatically shows up in the menu bar and Preferences pickers.

## Publishing a release

**Check for Updates** compares the app's version with the tag of the newest GitHub release that
isn't a draft or a pre-release. The repository has to be public for it to see any.

1. Raise `CFBundleShortVersionString` (and `CFBundleVersion`) in `Resources/Info.plist`, and
   commit and push that.
2. Make the disk image and the zip, which go in `dist/`:

   ```sh
   ./Scripts/make_release.sh
   ```

3. Publish them, with the same number as the tag:

   ```sh
   gh release create v0.2.0 dist/Compiz-Ultron-0.2.0-* --title "Compiz Ultron 0.2.0" --generate-notes
   ```

The build is for the kind of Mac it's made on, and the file names say which.

The app isn't notarised by Apple, so whoever downloads it has to allow it once in
*System Settings → Privacy & Security* before it opens.

## Further reading

- [EFFECT_DEVELOPMENT.md](EFFECT_DEVELOPMENT.md): the shader pitfalls worth knowing up front
  (why a first-pass noise shader reads as a disconnected blob, a one-sided-decay bug that
  silently leaves a permanent black trail behind an effect, per-effect canvas padding), and how
  to test an effect with no Screen Recording permission and no one watching the screen: the
  self-screenshot technique (`Scripts/shot.sh`), driving the UI via Accessibility, timing
  pitfalls, and the green-screen test for verifying transparency.
- [INCINERATE.md](INCINERATE.md): matching a close effect to a reference GIF frame by frame,
  starting it at the click point, and rendering frames offline.
- [WOBBLY.md](WOBBLY.md): replacing an easing-curve "wobble" with Compiz's spring-mass model,
  and why the grab stays pinned after release.
- [COMPIZ_EFFECTS.md](COMPIZ_EFFECTS.md) and [BURN_MY_WINDOWS.md](BURN_MY_WINDOWS.md): how the
  ported effects were translated, and where they differ from the originals.
- [RETROSPECTIVE.md](RETROSPECTIVE.md): what we'd do differently if we rebuilt the project from
  scratch.
