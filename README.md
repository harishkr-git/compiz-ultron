# Compiz Ultron

A macOS menu-bar app that gives *any* window — Finder, Safari, TextEdit,
whatever — an animated close/open effect, with effects ported straight from
Burn-My-Windows and Compiz:

- 18 Burn-My-Windows effects with all their settings (Apparition, Aura Glow,
  Broken Glass, Doom, Energize A and B, Hexagon, Incinerate, Matrix, Morph,
  Paint Brush, Pixel Wheel, Pixel Wipe, Snap of Disintegration, Team Rocket,
  TV Effect, Venetian Blinds, Wisps); see Docs/BURN_MY_WINDOWS.md.
- 29 Compiz effects with all their options; see Docs/COMPIZ_EFFECTS.md.
- Hand-made effects in the same style: Burn, Pixelate Dissolve, Magic Lamp,
  Airplane, Beam Up, Curved Fold, Zoom, Glide, Sidekick and Dream.

Every effect list is sorted A to Z, and an effect that works both ways has
the same name in the Close and Open lists. For its own windows the app also
offers an adjust effect for maximize/minimize (Compiz-style wobbly or
the system default), wobbly windows while dragging, and focus effects.
Other apps' windows wobble too: while dragged (with snapping), when
maximized or restored by double-clicking the title bar, and after a resize.

## Why it works this way

macOS has no public (or usable private) API to hook into WindowServer's own
compositing the way GNOME Shell extensions can. So Compiz Ultron doesn't modify the
real close/open animation — it **simulates** it: it watches window lifecycle
events system-wide via the Accessibility API, grabs a screenshot of the
window via ScreenCaptureKit, and plays a GPU shader effect over an overlay
window placed exactly where the real window is/was. Visually it reads the
same; it's just not the literal compositor pipeline.

Known limitations:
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
  (currently just Preferences). Other apps' windows get most of it
  (`ForeignWobble`; see Docs/WOBBLY.md): a press on a title bar captures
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

Only the Xcode Command Line Tools are installed on this machine (no full
Xcode), so the build uses Swift Package Manager's legacy "native" build
system and compiles the Metal shaders **at runtime** from an embedded source
string rather than as an offline `.metallib` (the offline `metal`/`metallib`
compiler ships only with Xcode.app).

```sh
./Scripts/build_app.sh   # builds + assembles + ad-hoc signs Compiz Ultron.app
open Compiz Ultron.app
```

Or just `swift build --build-system native -c release` to iterate on the
binary directly without re-bundling.

## First launch: permissions

Compiz Ultron needs two permissions, both prompted automatically on first launch:

1. **Accessibility** — to see window-created/destroyed events for every app.
2. **Screen Recording** — to screenshot a window's content for the effect.

If you miss a prompt, grant them manually in *System Settings → Privacy &
Security → Accessibility* / *Screen Recording*, then relaunch (or use the
"Open Settings" buttons in Compiz Ultron's own Preferences window). Because the
app is only ad-hoc signed, re-running `build_app.sh` keeps the same bundle
identifier (`com.craftanything.compiz-ultron`) so the grants should carry over
across rebuilds without needing to re-approve each time.

Compiz Ultron runs as a menu-bar-only app (no Dock icon) — look for the flame
icon. The menu lets you toggle it on/off, pick the close/open/adjust
effect, and open the full Preferences window. Its Close, Open and Adjust
tabs show the picked effect's own adjustments under the picker, modeled on
Compiz's per-animation options: duration, plus things like fire colour,
flame height, beam count, springiness or wobble stiffness. Each tab has a
Reset to Defaults. The window also has excluded apps and permission
shortcuts.

## Project layout

```
Package.swift
Sources/CompizUltron/
  main.swift                     entry point
  AppDelegate.swift               permission flow + startup
  WindowWatcher.swift             AX observers, window lifecycle, screenshot cache
  WindowCapture.swift             window + backdrop capture (ScreenCaptureKit), own-window capture
  AccessibilityBridge.swift       AXUIElement -> CGWindowID (private API), frame/pid helpers
  Geometry.swift                  AX (top-left origin) <-> AppKit (bottom-left origin) frame conversion
  PermissionsManager.swift        Accessibility / Screen Recording permission handling
  StatusBar/StatusBarController.swift   menu bar icon + menu
  Preferences/Settings.swift             UserDefaults-backed settings
  Preferences/PreferencesWindowController.swift   plain AppKit prefs panel (Close/Open/Adjust tabs)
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
  Effects/WobblyWindow.swift      NSWindow subclass: adjust effects for zoom/miniaturize + wobbly drag
  Effects/WobblyMesh.swift        Compiz-style spring-mass model drawn as a Bézier-patch mesh
Resources/Info.plist              app bundle Info.plist (LSUIElement = true)
Scripts/build_app.sh              build + bundle + ad-hoc codesign
Scripts/shot.sh                   self-screenshot helper, see Docs/EFFECT_DEVELOPMENT.md
Docs/EFFECT_DEVELOPMENT.md        shader + testing lessons for building new effects
Docs/INCINERATE.md                how the Incinerate close effect was matched to its reference
Docs/COMPIZ_EFFECTS.md            the Compiz ports: sources, renderers, and where they differ
Docs/BURN_MY_WINDOWS.md           the Burn-My-Windows ports: translation, hand fixes, where they differ
Docs/RETROSPECTIVE.md             what we'd do differently if we rebuilt the project from scratch
Docs/WOBBLY.md                    how the wobbly adjust effect's physics was built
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

See [`Docs/EFFECT_DEVELOPMENT.md`](Docs/EFFECT_DEVELOPMENT.md) for the shader
pitfalls worth knowing up front (why a first-pass noise shader reads as a
disconnected blob, a one-sided-decay bug that silently leaves a permanent
black trail behind an effect, per-effect canvas padding) and for how to
actually test an effect in an environment with no granted Screen Recording
permission and no one watching the screen live — the self-screenshot
technique (`Scripts/shot.sh`), driving the UI via Accessibility, timing
pitfalls, and the green-screen test for verifying transparency.

Two effects have their own write-ups:
[`Docs/INCINERATE.md`](Docs/INCINERATE.md) covers matching a close effect to
a reference GIF frame by frame, starting it at the click point, and
rendering frames offline. [`Docs/WOBBLY.md`](Docs/WOBBLY.md) covers
replacing an easing-curve "wobble" with Compiz's spring-mass model, and why
the grab stays pinned after release.
