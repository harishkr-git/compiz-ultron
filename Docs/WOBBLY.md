# How the Wobbly adjust effect was built

Wobbly is one of the two **Adjust effect** choices (Wobbly, System Default). It makes maximize, restore and minimize jelly-like, and makes a
window wobble while you drag it by its title bar. It is modeled on Compiz's
"Wobbly Windows" plugin.

This page explains why the first wobble felt wrong, how the physics was
rebuilt on Compiz's model, the one place it deliberately differs from
Compiz, and how it was tested.

Code:
- `Sources/CompizUltron/Effects/WobblyMesh.swift`: physics and rendering.
- `Sources/CompizUltron/Effects/WobblyWindow.swift`: hooks zoom, minimize and
  title-bar drags, and picks the effect.
- `meshVertex`, `meshFragment` and `meshShadowFragment` in
  `Sources/CompizUltron/Effects/ShaderSource.swift`: the shaders.

Related: [`EFFECT_DEVELOPMENT.md`](EFFECT_DEVELOPMENT.md) for general lessons,
and [`INCINERATE.md`](INCINERATE.md) for the same kind of write-up for the
Incinerate close effect.

## 1. Why the first wobble felt "sticky"

The original maximize/minimize "wobble" was not physics. It:

1. interpolated the window's **rectangle** from the start frame to the end
   frame with an elastic-out easing curve that overshoots past 1 and
   settles back, and
2. drew the captured texture into that rectangle with a sine ripple that
   faded out over time.

That reads as the window being **attached to a corner and springing out of
it**, which is how it was described in testing. The rectangle's origin and
size both overshoot, so one corner appears fixed and the far side flings
past and snaps back. A ripple on top doesn't turn a rectangle into jelly.
Real wobble needs parts of the window moving *independently*: the part you
hold follows you, and the rest lags and catches up.

There was also no drag wobble at all, because AppKit moves the window
itself during a title-bar drag.

## 2. The model: copied from Compiz

The Compiz plugin source (`plugins/wobbly.c` in compiz-reloaded) gave the
model:

| | Compiz |
|---|---|
| Masses | A 4×4 grid, 16 in all |
| Springs | Between horizontal and vertical neighbours only. Each spring's rest length is a *vector*: one grid cell (width/3, height/3) |
| Spring force | `stretch = 0.5 * (b - a - restOffset)`; `a += k * stretch`, `b -= k * stretch` |
| Friction | `force -= friction * velocity` |
| Integration | `velocity += force / mass; position += velocity`, in fixed 15 ms steps |
| Defaults | `spring_k` 8, `friction` 3, mass 15 |
| Grab | The mass nearest the pointer is pinned and moves with the pointer; all others move only through springs |
| Rendering | A bicubic Bézier patch through the 16 masses, tessellated into a finer grid |
| At rest when | summed \|velocity\| < 0.5 px/step **and** summed \|force\| < 20 |

Compiz Ultron's version (`WobblyMesh`) keeps that model and its constants. The
changes are below.

### Vector rest lengths make it a window, not a net

Each spring's rest length is an offset *vector* (one cell right, or one cell
down), not a scalar distance. So the springs resist shear and rotation as
well as stretching. With only neighbour springs and no diagonals, the
lowest-energy state is still a rigid, upright rectangle. That is why the
grid always settles back into a clean window shape.

### Converted to per-second units

Compiz runs whole 15 ms steps per repaint. At 120 Hz a frame is 8.3 ms, so
some frames would get one step and some none, and the motion would stutter.
The constants are converted so the same physics can run in small, even
substeps:

```
springK  = k / (mass * 0.015²)          ≈ 2370 s⁻²
friction = friction / (mass * 0.015)    ≈ 13.3 s⁻¹
substep  = 1/600 s, semi-implicit Euler
```

The motion is the same as Compiz's: the lowest mode is about 4 Hz with a
damping ratio of about 0.26, so it settles in about 0.6 s. But it now
runs smoothly at 60 Hz, 120 Hz or ProMotion rates. The settle thresholds
are converted the same way: 0.5 px/step becomes about 33 px/s, and force 20
becomes 2.5 px of summed stretch.

### Bézier patch, not the raw grid

The window is drawn on a 20×20 mesh whose vertices are evaluated from the
bicubic Bézier patch through the 16 masses (Bernstein weights are
precomputed per row and column). With the masses evenly spaced, the patch
gives back the flat window exactly, so the first frame is pixel-identical
to the real window. When the grid bends, the patch bends smoothly instead
of creasing at cell edges.

## 3. Using one model for drags and for maximize/minimize

| Action | What is pinned | What moves it |
|---|---|---|
| **Drag** | The mass nearest the cursor | It moves by exactly the window's own movement, so constrained moves (e.g. not under the menu bar) are respected |
| **Maximize / restore / minimize** | The four corner masses | The corners slide to the new frame's corners over Wobbly's Duration setting (default 0.36s) with ease-out-cubic, and spring rest lengths change with the size. The body lags and bulges, then settles |

Compiz also anchors the corners when a window is maximized. Sliding the
corners over a short ease, rather than jumping them, keeps the maximize
lively without the violent first-frame stretch an instant jump causes.

As in Compiz, grabbing gives the grabbed mass's neighbours a small kick
toward it (`velocity -= offset * 0.05 / 15 ms`), so taking hold of the
window produces a visible squish.

## 4. The deliberate difference from Compiz: keep the grab pinned on release

In Compiz, releasing the mouse unpins the grabbed mass. The window then
comes to rest wherever the free-floating model settles, not where you let
go. How far off that is depends on how much the body is still swinging at
release, so the window can visibly shift after you drop it.

Three approaches were measured with the same scripted drag (accelerate,
stop, hold briefly, release while still swinging), by how far the model
came to rest from the drop point:

| Approach | Resting offset |
|---|---|
| Compiz (unpin on release) | ~4px. Larger if released mid-swing |
| Unpin, but remove the body's net momentum on release | ~10px, *worse*. The body was mid-swing, so it settled around its swung centre of mass |
| **Keep the grabbed mass pinned until settled** | **0px.** The rest of the body wobbles back into shape around the point you held |

The last one is what shipped. It is exact by construction, whatever the
swing at release. Because the real window has been moved to
the drop point all along and the pinned mass is rigidly tied to it, the
model's rest shape *is* the real window's frame. Settling needs no final
move: show the real window and remove the overlay.

## 5. Making the overlay a convincing stand-in

While the window wobbles, the real window is hidden (`alphaValue = 0`) and
a click-through, screen-sized overlay draws the mesh. For that to be
seamless:

- **Capture the whole window, as the window server draws it.** The first
  capture only took the content view, so the title bar disappeared. The
  next one rendered the frame view (NSThemeFrame) with `layer.render(in:)`,
  but on macOS 26 the translucent title bar, tab-view backgrounds and the
  Liquid Glass tab strip are composited by the window server, outside the
  app. Those areas came out empty: the title bar looked dark, and whatever
  was behind the window showed through the overlay. `captureOwnWindow` now
  uses ScreenCaptureKit's own-process content (`SCShareableContent
  .currentProcess`, macOS 14.4+), which needs no Screen Recording
  permission and matches light/dark mode exactly. It takes 40–110 ms, so a
  drag starts capturing on mouse-down; the real window follows the mouse
  until the image arrives. An alpha-0 window captures blank, but one moved
  off every display captures fine. The layer render, drawn over an opaque
  window-background base, is the fallback.
- **Round the corners yourself.** The captured image is square-cornered,
  because the window server only rounds the corners on screen. Clip to the
  window's corner radius before rendering: 16pt on macOS 26, read from the
  frame view's private `_cornerRadius`, with 10pt as the fallback.
- **Fake the shadow.** A window with `alphaValue = 0` loses its shadow too.
  A second mesh, built from the same Bézier patch but pushed out 28pt past
  the edges and dropped 12pt, is drawn first. Its fragment shader uses a
  rounded-rectangle distance field to give a soft 40% shadow that bends
  with the window.
- **Capture large, scale down.** For a maximize, capture the window at the
  *target* size (temporarily moved far off-screen), so the texture is only
  ever scaled down and never blurry. That capture is asynchronous, so a
  borderless placeholder showing the window's current look stands in its
  place until the animation is on screen.

## 6. Taking over title-bar drags

AppKit normally moves the window itself during a title-bar drag, and the
app never sees the moves. `WobblyWindow.sendEvent` takes the drag over:

- **Mouse-down** is claimed only if all of these hold:
  - Wobbly is selected.
  - The point is in the title bar (above `contentLayoutRect`).
  - It's more than 6 pt from the left, right and top edges, and outside
    the rounded top corners (a corner-radius square). Resizing from any
    edge or corner therefore always works; a press there is a normal move
    or resize.
  - It isn't on an interactive title-bar control such as the traffic
    lights (checked with a hit test on the frame view). The title itself is
    an NSTextField, but a static label, so it doesn't count: a drag from
    the title text wobbles.

  Everything else goes to AppKit, so resizing still works.
- **Double-clicks.** The second press of a double-click is claimed as well.
  Pressing again soon after a click (to focus the window, say) and dragging
  used to be handed to AppKit as a double-click, which neither wobbled nor
  moved the window. If that press is released without moving, it's a real
  double-click: the app runs the system's title-bar double-click action
  (`AppleActionOnDoubleClick`: zoom by default, or minimize, or nothing).
- **The overlay only starts once the mouse has moved 3pt.** A plain click
  on the title bar doesn't flash an overlay.
- **Grabbing a window that's still wobbling** reuses that wobble's mesh;
  no new snapshot is taken at mouse-down, because the real window is hidden
  then and would capture blank. If the wobble settles in the moment between
  the press and the drag starting, the snapshot is taken as the drag starts
  instead. Before this, such a drag moved the window without wobbling.
- **On each drag event** the real (hidden) window is moved by hand
  (`setFrameOrigin`, run through `constrainFrameRect`), and the mesh's
  pinned mass moves by the same amount.
- **Grabbing again while it is still wobbling** keeps the same mesh and its
  motion; the content hasn't changed.
- **Zoom, minimize and close** first call `finishNow()`, so two overlays
  never fight over the same window.
- `finishNow()` tears the overlay down *before* calling back to the owner
  (inside `withExtendedLifetime`), because the callback is where the owner
  drops its reference to the mesh. The callback is given the mesh, so it
  needn't capture it: one that does keeps the mesh, its overlay and its
  captures in memory for good. Every drag or resize of another app's window
  did until December 2026, up to ~100 MB each time.

## 7. Testing

Screenshots (`Scripts/shot.sh`, ~1.3s each) are far too slow to catch a
wobble, so the physics was tuned offline:

1. Copy `WobblyMesh.swift` into a scratch directory with `private`
   stripped, next to `ShaderSource.swift`, `MetalContext.swift` and
   `Easing.swift`.
2. In a small `main.swift`, create a mesh, pause its view, and drive
   `grab` / `move(windowOrigin:)` / `release` / `transform(to:duration:)`
   and `simulate` on a fixed 120 Hz clock. Script a drag that accelerates
   away, stops, holds, then releases, and a maximize from a small window to
   nearly full screen.
3. Every few frames, render the real `meshVertex` / `meshFragment` /
   `meshShadowFragment` into an offscreen texture and save a PNG. Lay the
   frames out on a contact sheet.
4. Print `velocitySum`, `stretchSum` and the resting position at the end.
   This is how the numbers in section 4 were measured.

> One trap: measure against where the harness *actually* left the window,
> not where you meant it to. The scripted drag's last frame was at step
> 53 of 54, so it stopped at x = 794, not the intended 820. Measured
> against 820, every approach first looked 26px worse than it was, and a
> correct pinned result looked like an error. Check the harness's own
> numbers before blaming the model.

Then confirm in the real app:

- Drive a real title-bar drag with posted `CGEvent`s (mouse-down,
  smoothstep-paced drags at 120 Hz, mouse-up) from a tiny Swift tool, and
  check the final window position through Accessibility. It must equal the
  start position plus the mouse delta. Before scripting a drag, move the
  window to a known spot on the main screen: on a two-display setup it may
  open on the other display, and the drag then lands on whatever app is
  underneath.
- Click the zoom button twice for each effect and check the frames:
  maximize must equal the screen's `visibleFrame`, and restore must return
  to the exact pre-maximize frame.
- To trace the internal state, the system log may not be readable here
  (`log show` is denied, and zsh shadows `log` with a builtin, so call
  `/usr/bin/log`). Run the app binary directly with stderr redirected to a
  file and use temporary `NSLog`s, then remove them.

## 8. Limits

- **Other apps' windows.** `ForeignWobble` gives them the same wobble
  as our own windows, as far as macOS allows. Another app's window can't
  be hidden, so the overlay draws a capture of what's behind it (just
  around the window and its shadow) over it, and the wobbling capture of
  the window on top. An event tap (Accessibility permission) lets the
  real window be held still while the wobble plays, and put where the
  wobble came to rest only at the end: the mesh holds its last frame
  (`holdWhenSettled`) until the real window is there, then the overlay
  goes, with no fade.
  - **The cover is live, and only where the real window is.** Each
    frame, the cover is cut to the real window (and its shadow, plus
    16 pt) as the window server has it then, plus where it's landing
    once let go; everything else on every screen is the screen itself.
    Under that is the screen around the window, live (`LiveBackdrop`):
    ScreenCaptureKit screenshots of just that area, three in flight at
    once (about 60 a second, like the display), without the window and
    without any of our windows (the filter takes every app but ours, so
    even an overlay made mid-drag never captures itself). So a video
    playing behind or beside a held window, on either screen, keeps
    playing. Screenshots, not a stream: a stream lights macOS's
    screen-recording indicator in the menu bar for every drag (and,
    measured against these, stalled more often and cost more), while
    screenshots don't light it. A live frame draws over the still
    captures, so anything it doesn't span yet shows the still one; the
    first comes about 40 ms after the drag starts. Capturing starts only
    while a drag is held (or a maximize or resize wobble plays), so the
    landing spot, under the settling wobble, keeps the still capture.
    A capture is shared and outlives its last user by 1.5 s (idle), so a
    wobble of the same window straight after (grabbed again, say) has
    live frames at once. If screenshots fail five times in a row, it
    streams instead (`CU_LIVE_STREAM=1` forces that, for comparing).
  - **Dragging.** A press in a window's top 60 pt (title bar or unified
    toolbar) captures the window and what's behind it on every screen at
    once (about 100 ms; 60 ms later for a window behind others, so its
    title bar has redrawn as active) and uploads them as textures, in case
    the press becomes a drag (dropped after 2 s if not). A press on the
    close button only takes the window's picture, for its close effect.
    The drag starts as soon as the window server
    shows the window moved, checked on each drag event (Accessibility's
    "moved" notification comes ~0.1 s later, by when a fast drag has
    carried the window far, even onto another screen, where it would show
    through, held, beside its wobble); the notification still starts it if
    that check missed it. Usually the captures are already in. Until they are, the window just follows
    the mouse. Then the tap stops passing drag events on, and the mesh is
    built where the window really is: it shows about 20 ms later (40 ms
    for the first drag after launch, while Metal builds its pipelines).
    The mesh follows the mouse at the offset from the press, and snaps
    (Snap key) as our own windows do. Moves already on their way still
    land after the hold; the cover follows the window there, read from
    the window server every frame (Accessibility's position lags ~0.1 s
    behind a fast drag). The press's
    frame (not the one last seen settled, which a move nothing noticed
    leaves out of date) decides whether the drag is a title-bar drag and
    sets the grab offset. The window keeps below the menu bar of the
    screen the mouse is on (or the nearest one).
  - **Letting go.** The release is held back while a cover of what's
    behind the window's new place goes up (the press's capture on its
    own screen; on another screen, a capture taken as soon as the window
    or its shadow reaches it, from a fresh window list so our overlays
    are left out). Once that frame is on screen, the release is passed
    on and the system moves the window there as it would for any drag,
    while the wobble settles over it. So a click on the settling window
    reaches the real window, and it lands where it should. An
    Accessibility move isn't used for this: some apps (VS Code and other
    Electron apps) refuse one to some places straddling two displays,
    and even jump back to an earlier position. It's used only to correct
    the place once the wobble settles, and not at all when the window is
    already there. If the release is missed entirely, a 50 ms check of
    the mouse button lets the drag go, and a watchdog (every 0.5 s) ends
    any drag that outlives the button or a wobble that never settles, so
    one stuck drag can't leave every later drag of every window
    unwobbled.
  - **Grabbing it again while it settles.** The press waits (sending the
    held-back release first) until the window server has the window
    where it was let go, by its top-left corner, nudging it there after
    40 ms and giving up at 150 ms. Let through earlier, the press would
    hit whatever was there before, and an Accessibility move after it
    would cancel the drag it starts. Drags and a release meanwhile wait
    with it. The wobble then ends at once, without moving the window
    again, and the new drag starts from the last one's captures (the
    backdrops never include the window), so it's held from its first
    move. A window can land at another size (some take the size they
    last had on that screen): then only the window is captured again,
    before the press is let through, since a capture of a window being
    dragged waits for the drag to end.
  - **Across displays.** The overlay is one panel per screen: the main
    one runs the model and draws each frame into the others the window
    reaches, each made the first time it does. Each is in its own
    screen's colour space, the one its captures come in (byte
    for byte the profile AppKit reports), with the window's capture
    converted into it once; drawn in the first screen's space, the other
    screen's cover showed as a lighter patch.
  - **Measured** with a guarded test matrix of 41 drags of a test window
    over a green screen with a "video" band (a yellow bar sweeping a
    blue band on each screen at 60 fps): same screen at four speeds and
    a tiny drag, into each menu bar, each way across the displays, back
    and forth within one drag, a drop straddling both, fast zigzags on
    each screen and across them, fast circles over the edge, far ends of
    both screens and back three times without letting go, corner to
    corner, along the bottom edges with the window mostly off screen,
    rapid crossings of the seam, flicks to the far ends, a pause at
    each end, a click 100 ms after letting go, and a second drag 5, 20,
    50 and 100 ms after letting go, on the same screen and back across.
    Both screens are recorded throughout and every frame checked for a
    second copy of the window and for a second or stopped bar: every
    case wobbles (the second drags too), ends exactly where expected with
    no overlay left behind, the real window is in place (so a click on
    its title bar reaches it) 30 to 100 ms after letting go, and the
    video keeps playing on both screens. Against the same matrix with a
    stream instead of screenshots, the recording indicator came on for
    every drag (none with screenshots), the video behind stopped for 3+
    frames 7 times (up to ~0.5 s; once with screenshots, ~70 ms), and
    the capture service used about 60% CPU during drags (12% with
    screenshots, ours 4% more).
    On both displays (the built-in one in Display P3), the cover matches
    the screen it hides to within capture noise, and the last wobble
    frame and the real window are identical.
  - **Maximize and restore by double-clicking the title bar.** A second
    click on a plain spot (not a control) in a window's top 36 pt is
    taken, unless System Settings' title-bar double click is set to
    Minimize or nothing, or the window already fills the screen with no
    frame of ours to restore. The mesh glides to the visible frame
    (corners pinned) or back to the saved frame (middle anchor) over
    Duration, and the real window is resized at the end, 80 ms before the
    overlay goes so it has redrawn. The capture is at the old size, so a
    maximize shows the old layout stretched until the real window takes
    over.
  - **Anything else** (a resize by an edge, a zoom from the app's own
    button, a menu or a shortcut) is only seen afterwards. When it's over
    (the mouse let go, or no notification for 30 ms), the window and its
    shadow are covered and the mesh is flung with the change's momentum:
    for a resize by hand, each edge's speed over its last ~60 ms, as our
    own windows do, the wobble showing within about 50 ms of letting go
    (what's behind the window is captured while it's being resized); for
    a zoom, the whole change over 0.3 s, at most 1500 pt/s, about 0.1 s
    after it. The corner that moved least is held still, so the mesh
    settles exactly on the real window. Entering or leaving full screen
    doesn't wobble.
  - **Not offered** for other apps: minimize, Shiver, focus effects.
- **No real Dock tile.** Compiz Ultron has no Dock icon, so minimize shrinks
  toward a small rect at the bottom-centre of the screen and hides the
  window. Reopen it from the menu bar.

## 9. Adjustments

In Preferences, on the Adjust tab with Wobbly selected. These are Compiz's
Wobbly options, with its defaults and ranges; Duration is ours.

- **Duration:** how long a maximize/restore/minimize takes to reach the new
  frame (default 0.36s). The wobble itself then settles at its own pace.
- **Spring K:** Compiz's `spring_k` (default 8, range 0.1–10). Higher gives a
  firmer, faster jiggle; lower a looser, slower one.
- **Friction:** Compiz's `friction` (default 3, range 0.1–10). Higher settles
  sooner; lower wobbles for longer.
- **Grid resolution / Min grid size:** Compiz's `grid_resolution` (default 8)
  and `min_grid_size` (default 8 pt). The window is drawn as about
  Grid resolution cells across, each at least Min grid size; the spring
  model itself stays 4 × 4.
- **Map effect:** Compiz's `map_effect`: None (default) or Shiver when a
  window appears (after its open effect).
- **Focus effect:** Compiz's `focus_effect`: None (default) or Shiver when a
  window becomes active.
- **Snap key / Snap inverted:** Compiz's `snap_key` (default Shift) and
  `snap_inverted`. Snapping is on while the key is held, or while it isn't
  if inverted.
- **Maximize effect:** Compiz's `maximize_effect` (default on). Off, a
  window maximizes and restores without wobbling.

The "at rest" check scales with Spring K. Compiz's force threshold of 20
becomes 20 / Spring K of summed stretch, so a softer window isn't cut off
mid-wobble.

## 10. The rest of Compiz's Wobbly

Ported from `plugins/wobbly.c` (compiz-reloaded):

- **Shiver** (`modelAdjustObjectsForShiver`). Every free mass gets a push
  outward from the window's centre: its offset normalised by the window's
  size, times a random 0–7.5 pt per Compiz step. With the default friction
  it's a quick jiggle of a few points that dies away in about 0.3 s, as in
  Compiz. It runs as the Map effect, as the Focus effect, and from the
  menu bar's **Shiver Window** (Compiz's `shiver` action).
- **Snapping** (`modelStepObject`, `objectRelease*Edge`, `find*Edge`). An
  edge mass moving toward an edge within 25 pt (`EDGE_DISTANCE`) is pulled
  in, and sticks once it crosses it. It tears free when one step's worth of
  spring pull exceeds 13 pt (`EDGE_VELOCITY`), jumping by twice that.
  Targets:
  - the edges of the screen's usable area;
  - the facing edges of other on-screen windows. Their bounds are readable
    without permission; this app's own windows are skipped.

  Opposite edges exclude each other, as in Compiz. When a window is let go
  while snapped, the grab is released and the window settles against the
  edge; the real window is then moved to where the model came to rest.
- **Maximize anchoring.** Maximize pins the four corners, as Compiz's
  `modelAddEdgeAnchors` does. Restore pins only the middle anchor, Compiz's
  object 5, a third of the way in. Dragging a maximized window moves its
  four pinned corners together, so the body wobbles inside them.

Where this departs from Compiz:

- **Escape velocity.** Compiz also lowers a stuck edge's escape speed every
  frame once the window is let go while still stretched
  (`modelReduceEdgeEscapeVelocity`). Ported as is, the edge came loose at
  once and the window's swing carried it past the edge it had just snapped
  to (measured: x = −14 instead of 0). That step is left out.
- **Shiver anchor.** Every shiver pins the middle anchor, as Compiz's Shiver
  action does. Compiz's Map and Focus shivers leave the model free, which
  lets the window drift a few points.
- **Resizing.** Compiz wobbles a window live while it's being resized,
  because it draws the real window every frame. On macOS the window's
  content is redrawn live during a resize, so a snapshot can't stand in for
  it. Instead the wobble starts when the resize ends: each edge's speed over
  the last ~60 ms becomes the masses' velocity, and the corner that moved
  least is held still. The dragged side overshoots and springs back. A
  resize that came to a stop before release has no momentum and doesn't
  wobble.
- **Window matches.** Compiz's per-window-type matches (`map_window_match`,
  `focus_window_match`, `grab_window_match`, `move_window_match`) aren't
  offered. Without the Accessibility permission only this app's own windows
  are affected.

### Focus effects (core animation plugin)

The Focus tab (and the menu bar's Focus Effect) offers Compiz's focus
animations: None (default) and Wave, 0.3 s by default.

- **Wave:** the Wave effect's wave runs down the window once, with no fade.
  It uses the same Wave width and Amplitude options.
- **Dodge isn't offered.** Compiz's Dodge makes other overlapping windows
  step aside and back. It was built, but it can only move this app's own
  windows, and there's only one, so it never visibly did anything. It was
  removed.

A click that focuses a window runs its focus effects on release, and not at
all if the click becomes a drag, so a focus effect never fights a drag.
