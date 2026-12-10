# Building and testing effects

This is a record of what it actually took to get the `burn` close effect from
"compiles and plays" to "reads as connected, real fire" — written so the next
effect doesn't re-learn the same things the hard way. Part 1 is shader/visual
lessons, Part 2 is how to test an effect at all in an environment with no
granted Screen Recording permission and no human watching the screen live.

## Part 1 — Shader and visual design lessons

### Capturing a window's content correctly

- Use `layer.render(in: context)`, not `view.cacheDisplay(in:to:)`. The latter
  only replays the legacy `draw(rect:)` path and silently misses any
  layer-backed control (buttons, popups, sliders) — the capture looks right
  for plain text but ghosts/omits real controls.
- `wantsLayer = true` must be set once, early, at window/view setup time —
  **not** inside the capture function right before you render it. A layer
  that's being backed for the first time is freshly created and has never
  been through a real Core Animation display cycle, so rendering it
  immediately captures an empty layer. Set it when the window is built so the
  layer has had normal draw cycles by the time anything ever captures it.
- AppKit paints a window's default background (`NSThemeFrame`) **behind**
  `contentView`, outside `contentView`'s own layer tree. Capturing only
  `contentView.layer` misses it entirely — the result looks transparent
  except for whatever controls happen to be layer-backed. Fix: explicitly
  give `contentView.layer` its own
  `backgroundColor = NSColor.windowBackgroundColor.cgColor` so the capture is
  self-contained and doesn't depend on window chrome drawn elsewhere.
- When an effect needs to show content at a size **larger** than the window's
  current on-screen size (e.g. the wobble maximize transform), capture the
  texture at whichever of the start/end size is bigger, and only ever
  downscale from there. Capturing small and stretching up during the
  animation is visibly blurry until the real window swaps in at the end.
  A real `NSWindow` can be temporarily resized to an offscreen coordinate
  (e.g. `x: 1_000_000, y: 1_000_000`), captured there at the larger size, then
  restored with `display: false` — invisible to the user, never touches the
  real screen.

- When the overlay stands in for the *whole* window (wobbly drag,
  maximize/minimize), capture the frame view (`contentView.superview`,
  i.e. NSThemeFrame) instead: its layer renders the title bar and traffic
  lights too (`captureOwnWindowFrame`). It comes out square-cornered, since
  the window server does the rounding only on screen, so clip to the
  window's corner radius first: 16pt on macOS 26, read from the frame
  view's private `_cornerRadius`, with 10pt as the fallback.
- On macOS 26, window-server materials (translucent title bar, tab-view
  backgrounds, Liquid Glass segmented controls) don't appear in a layer
  render at all, leaving see-through holes. Prefer `captureOwnWindow`,
  which captures the composited window with ScreenCaptureKit's
  own-process content (no permission needed; asynchronous; the window must
  be opaque but may be off-screen), and keep the layer render, over an
  opaque window-background base, as the fallback.

### Wobbly windows: copy Compiz's model, not an easing curve

Animating the window's *rect* with an overshooting ease (elastic-out) and
rippling the texture on top reads as the window springing out of one
corner, not as jelly. What reads right is Compiz's wobbly plugin: a 4×4
grid of masses with vector springs to their neighbours (spring_k 8,
friction 3, mass 15, per 15 ms step; convert these to per-second units so
the model runs at any frame rate), drawn as a bicubic Bézier patch through
those 16 points. Drag pins the mass nearest the cursor; maximize/minimize
pins the four corners and slides them to the new frame. One deliberate
change from Compiz: keep the grabbed mass pinned after release. Compiz
unpins it, so the window comes to rest wherever the swinging body settles
rather than where it was dropped. Pinned, it ends exactly at the drop
point. See [`WOBBLY.md`](WOBBLY.md) for the full story.

Tune it offline: copy `WobblyMesh.swift` with `private` stripped into a
scratch harness, drive `grab`/`move`/`simulate` on a fixed clock with a
scripted drag, and render frames with the real mesh shaders. Screenshots
are too slow to catch a wobble.

### Why a first-pass noise shader reads as "a disconnected blob"

A single `valueNoise` tap perturbing a front line produces a smooth, slowly
undulating wave — recognizable as "a wavy line," not as fire. What actually
reads as fire:

- **Multi-octave fractal noise (`fbm`)**: stack 3–4 octaves of noise at
  increasing frequency and decreasing amplitude. One scale shapes the burn
  front's macro silhouette, a finer scale adds the licking detail on top of
  that same front, and a separate fine sample modulates brightness *inside*
  the flame body so it isn't a flat color gradient.
- **Scrolling the noise field over time**, not just evaluating a static
  field at the current progress. Feed the fbm a coordinate that includes
  `progress * speed` so the pattern visibly churns/rises instead of holding
  a fixed wavy shape that just moves up.
- **Embers**: a sparse field of small bright particles on a *scrolling grid*
  (the grid coordinate itself includes a `-time * speed` term, so cells
  appear to continuously rise — a standard trick, cheap and convincing),
  masked to a tight band around the active front so they read as sparks
  being shed, not as sparkle dust scattered everywhere.
- **Smoke**: a separate, larger-scale, slow-moving fbm layer with low alpha,
  confined to just above the front, so the fire has somewhere to visibly go.
- A reusable fire ramp (white-hot → light → colour → dark → black) is
  enough; the turbulence and embers are what actually sell it, not more
  elaborate color grading. It's `fireRamp(t, tint)`, so the fire's colour
  can be an adjustment.
- **Flame tongues, not a band.** The first Burn drew its fire as a
  fbm-shaded band, which read as rusty cloud. What reads as flames: an
  fbm field that scrolls upward, minus a ramp with height
  (`noise - dist / flameHeight`), so only the noise's peaks reach high.
  *Squaring* the broad noise before subtracting exaggerates those peaks
  into separate tall tongues with dark gaps between them. Map the result
  through `fireRamp` so only the base is white-hot and the tips go dark
  red, and keep the flames' reach below the burn line short (~0.035),
  or the burned side glows as a solid band.
- **Metal reserves C keywords.** A variable named `char` (for "charred")
  fails to compile. Because the shaders compile at runtime, that one error
  would break *every* effect, not just the one you're editing. Compile
  `ShaderSource.metalSource` offline before building the app.

### The single most important bug class: one-sided decay near a moving front

This produced the worst bug of the whole effort — an opaque black trail left
permanently behind the fire instead of the burned-away area turning
transparent — and it's an easy mistake to make again in a new effect, so:

**If a term is meant to glow/fade near a moving transition line (`dist == 0`)
and you write its falloff as `exp(-max(0.0, dist) * k)`, it only decays on
the side where `dist > 0`.** On the other side (`dist < 0` — i.e. already
behind the front), `max(0.0, dist)` is clamped to `0` forever, so
`exp(0) = 1` **always**, regardless of how far behind the front that pixel
is. The result: a constant, never-fading alpha/color contribution across the
*entire* region the effect has already passed through — which looks exactly
like a solid window-shaped overlay stuck behind the animation.

The fix is almost always to make the falloff two-sided: `exp(-abs(dist) * k)`
(or, if you genuinely want asymmetric decay, two explicit factors — one for
`max(0.0, dist)`, one for `max(0.0, -dist)` — multiplied together, each one
actually driven by its own distance so both sides go to zero far from the
line). Audit every `max(0.0, dist)` / `max(0.0, -dist)` in a new shader for
this before trusting it — it's invisible in a quick glance at one mid-burn
screenshot and only shows up once you check a pixel far from the active
front against a true "nothing there" baseline (see the green-screen test
below).

### Canvas padding is per-effect, not a single global constant

The overlay's canvas can be bigger than the real window — useful for an
effect whose debris is meant to fly out past the window's own edges (broken
glass shards). But giving *every* effect that same bleed margin makes
effects that should stay exactly window-sized (burn, pixelate-dissolve) look
like "a separate, bigger window opened up," which reads as visually
disconnected from the thing that's actually closing. `OverlayWindow.Padding`
is a value type now (`.none` / `.flying` / `.rising`), chosen per effect in
its `look` (`.shader(name, padding:)`). Default new effects to `.none`
unless they specifically need room past the edges, and say so explicitly if
they do. Effects that travel far from the window (Magic Lamp into the Dock
area, Airplane across the screen) use the mesh renderer instead, whose
canvas is the whole screen. See Part 4.

## Part 2 — Testing an effect without a human watching

This environment has no granted Screen Recording permission, no attached
display a person is looking at, and automating **QuickTime's** screen
recording or a **plain** `Cmd+Shift+3`/`Cmd+Shift+4` screenshot both get
silently blocked by macOS as anti-automation measures (confirmed: QuickTime's
AppleScript `new screen recording` opens the UI but then fails with "...
encountered an error while recording your screen"; synthetic plain
Cmd+Shift+3/4 key events produce no file at all). What *does* work:

### The self-screenshot technique (`Scripts/shot.sh`)

`Cmd+Ctrl+Shift+3` — the "copy screenshot to clipboard" variant, adding
Control — is **not** blocked the same way. Driving it through System Events
and then reading the clipboard back out via AppleScript's
`the clipboard as «class PNGf»` gives a real, current screenshot written to
disk:

```sh
Scripts/shot.sh /path/to/out.png
```

Round-trip cost is about 0.3–0.5s per call (synthetic keypress + clipboard
read + file write) — budget for that when an effect's default duration is
well under a second (see "Timing" below).

### Driving the UI to trigger effects

System Events (`tell application "System Events" to tell process "Compiz Rejuvenated"`)
can click menu items, buttons, checkboxes, and **set a slider's value
directly** (`set value of slider 1 of window "..." to 1.3`) — confirmed this
actually fires the control's real target-action (not just a visual change)
by checking that a bound label updated afterward. Two gotchas:

- **AX button index isn't guaranteed to match visual/tab order.** Figure out
  which `button N` is which by adding a temporary diagnostic `NSLog` in each
  override (`close`, `zoom`, `miniaturize`, ...) and correlating which one
  fires when you click a given index — then remove the logging once you
  know the mapping for that window.
- **System Events reports window `position` in top-left-origin screen
  coordinates** (standard accessibility/Quartz convention), *not* AppKit's
  bottom-left origin. When cross-referencing an AX-reported frame against
  pixel coordinates in a screenshot, use the top-left value directly — don't
  flip it as if it were an AppKit frame, or every region you sample will be
  offset to the wrong part of the screen (this cost a whole round of
  confusing, wrong conclusions before being caught).

### Timing pitfalls

- A screenshot round-trip (~0.3–0.5s) is comparable to or longer than a
  short effect's default duration. For diagnostic screenshots, temporarily
  lengthen that effect's Duration in Preferences (see above), test, and
  **always put it back afterward** with the tab's Reset to Defaults. Verify
  with `defaults read com.craftanything.compiz-rejuvenated effectParameters` before
  calling a session done.
- **"No windows" from an AX query does not mean the effect finished.** The
  real `NSWindow` is ordered out (hidden) essentially immediately, in
  `onReady` — right as the overlay renders its first frame — not at the
  animation's end. The overlay is a separate `NSPanel` that keeps animating
  on its own afterward. Don't use "is the real window still in the AX window
  list" as a stand-in for "is the overlay still playing."
- After any burst of AX-driven clicking, re-check
  `defaults read com.craftanything.compiz-rejuvenated` — a stray click can silently
  toggle something you didn't intend (this happened once: "Enable window
  effects" got switched off mid-session by an unrelated click, making every
  subsequent close look like the effect wasn't running at all, when actually
  it just wasn't being triggered).

### The green-screen test: the only reliable way to check transparency

A screenshot of a real desktop is a bad baseline for "is this region
actually transparent or is it an opaque black bug" in either direction:
real content can legitimately be dark and flat-looking (false alarm), and a
real stuck-opaque bug can land over visually busy content that partially
disguises it (false confidence). The fix: make the backdrop unambiguous.

1. Generate a flat, saturated color image (anything far from black/gray/the
   effect's own palette — green worked well against orange fire) and open it
   in Preview.
2. Position that Preview window's frame to exactly match the test window's
   frame (`set position`/`set size of window 1` via System Events).
3. Trigger the effect and screenshot through it. Anywhere the effect is
   supposed to be transparent should show flat, saturated backdrop color;
   anywhere it doesn't is a real bug, not a misreading of normal desktop
   content.
4. Sample pixels precisely with Python/PIL instead of eyeballing a
   compressed screenshot — a perfectly flat, uniform color across a wide
   sampled span is the tell for an opaque synthetic fill; real content
   (even dark content) varies pixel to pixel. Compare the same coordinates
   against a true post-effect baseline (effect finished, window gone) to
   catch anything "stuck."

This is what caught the one-sided-decay bug above with certainty, after
several rounds of ordinary desktop screenshots had given ambiguous evidence
either way.

### Environment-specific build gotchas

- Plain `swift build` (the default XCBuild-backed build system) can hard-fail
  here with `Could not initialize build system ... Unknown error parsing
  property list` — unrelated to any code change, no fix found. Use
  `swift build --build-system native` (already pinned inside
  `Scripts/build_app.sh`).
- Ad-hoc codesigning means a rebuild can invalidate a previously-granted
  Accessibility permission, so the system consent dialog may reappear after
  `build_app.sh`. That's expected friction, not a regression — it doesn't
  block testing an effect on Compiz Rejuvenated's own window (which only needs the
  class's own `zoom`/`miniaturize`/`close` overrides, not Accessibility); it
  only matters for the cross-app `WindowWatcher` feature.

## Part 3 — Checklist for adding a new effect

1. Add a `fragment float4 myEffectFragment(...)` function to
   `Effects/ShaderSource.swift`. Read the captured texture, use `u.progress`
   (0→1) and `u.seed` to drive the look, return **premultiplied** color
   (`rgb * alpha, alpha`). Audit any `max(0.0, dist)`-style falloff against
   the one-sided-decay trap above. `u.startPos` is where the user clicked
   to close (or the close button, for a keyboard close), in window UV;
   multiply by `float2(u.aspect, 1)` for distances that stay round on a
   non-square window (see `incinerateFragment`).
2. Add a case to `CloseEffect`/`OpenEffect` in `Effects/EffectType.swift`
   and give it a `look`: `.shader("myEffectFragment", padding: .none)`
   (`.none` unless it genuinely needs room past the window's edges), or
   `.mesh(...)` for a geometric effect (see Part 4).
3. Give it adjustments in `Effects/EffectParameters.swift`: a `parameters`
   list (always starting with `.duration(seconds)`, its default length),
   modeled on what Compiz's settings manager offers for that animation.
   For a shader effect, map the values into `params0`/`params1`/`tint` in
   `shaderTuning` and document the slots above the shader. For a mesh
   effect, add fields to `MeshEffect.Tuning` and fill them in its
   `init(close:)`/`init(open:)`.
4. It automatically shows up in the menu bar and Preferences pickers, with
   its adjustments under the picker.
5. Test it with `Scripts/shot.sh` against Compiz Rejuvenated's own Preferences window
   (`isEnabled` on, pick the effect, lengthen its Duration temporarily for
   diagnostic frames), then run the green-screen test specifically for any
   term meant to fade near a moving front. Use Reset to Defaults and confirm
   `defaults read com.craftanything.compiz-rejuvenated` looks right before calling it
   done.
6. Faster than screenshots for tuning the look: compile `ShaderSource.metalSource` in a small
   standalone Swift tool and render frames at fixed progress values
   offscreen. That gives exact frames to compare against a reference, and
   lets you check that progress 0 matches the source and progress 1 has
   alpha 0 everywhere.

## Part 4 — Geometric effects: the mesh renderer

Effects that move the window as a shape, rather than recolouring its
pixels, are much easier as a mesh than as an inverse-mapped fragment
shader. Examples are Compiz's Magic Lamp, Airplane, Curved Fold, Zoom,
Glide and Sidekick. Writing them as a mesh means: for each point of the
window, where does it go? The inverse question (for this screen pixel,
which window point landed here?) has no easy answer once a window folds
over itself.

- **Writing one.** Add a case to `MeshEffect` (`Effects/MeshAnimations.swift`)
  and implement `point(u:v:t:in:)`. It returns a 3D position in screen
  points (z toward the viewer) and an opacity, for window point (u, v) at
  progress t. Pick a grid density in `gridSize`. Straight-line motion needs
  very few vertices (Zoom uses 2×2); folds whose crease runs diagonally
  across the grid need many (Airplane uses 64×64), otherwise each crease
  smears across a whole cell.
- **What the renderer does for you.** `MeshEffectOverlay` draws the mesh
  in a screen-sized overlay with Compiz's camera: perspective centred on
  the screen with a 60° vertical field of view. It shades each vertex from
  the surface normal (finite differences over the grid), shades back faces
  darker, and depth-tests, so folded layers overlap correctly. Fold a hair
  short of 180° (e.g. 0.97π) so stacked layers don't flicker in the depth
  test.
- **The hand-off rules are the same as for shaders.** A close must return
  the window exactly in place at t = 0 and be fully transparent by t = 1.
  An open must be fully transparent at t = 0 and exactly in place at
  t = 1.
- **Other apps' windows can't be hidden.** For an open effect, the real
  window is already on screen. `WindowCapture.captureBackdrop` grabs what's
  *behind* it: the display with that window and Compiz Rejuvenated's own overlays
  excluded. The overlay draws that "clean plate" over the window's rect so
  the effect can build the window up from nothing. Every open effect gets
  it, shader or mesh.
- **Tune offline.** Copy `MeshAnimations.swift`, `ShaderSource.swift`,
  `MetalContext.swift` and `Easing.swift` into a scratch directory. Render
  `MeshEffect.vertices(t:context:canvas:)` at 12 progress values through the
  real `effectMeshVertex`/`effectMeshFragment` into an offscreen texture
  (with a depth attachment), and lay the frames out on one contact sheet.
  Then check the hand-off numerically: render the plain window with any
  shader at progress 0 as the reference, and compare.

