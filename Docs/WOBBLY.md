# How the Wobbly adjust effect was built

Wobbly is one of the two **Adjust effect** choices (Wobbly, System Default). It makes maximize, restore and minimize jelly-like, and makes a
window wobble while you drag it by its title bar. It is modeled on Compiz's
"Wobbly Windows" plugin.

This page explains why the first wobble felt wrong, how the physics was
rebuilt on Compiz's model, the one place it deliberately differs from
Compiz, and how it was tested.

Code:
- `Sources/CompizRejuvenated/Effects/WobblyMesh.swift`: physics and rendering.
- `Sources/CompizRejuvenated/Effects/WobblyWindow.swift`: hooks zoom, minimize and
  title-bar drags, and picks the effect.
- `meshVertex`, `meshFragment` and `meshShadowFragment` in
  `Sources/CompizRejuvenated/Effects/ShaderSource.swift`: the shaders.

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

Compiz Rejuvenated's version (`WobblyMesh`) keeps that model and its constants. The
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
  drops its reference to the mesh.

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

- **Compiz Rejuvenated's own windows only.** macOS gives no way to hide another app's
  window and draw a stand-in in its place, so dragging or maximizing
  Safari or Terminal can't wobble. Today this means the Preferences window.
- **One screen.** The overlay covers the screen the window was on when the
  effect started. If you drag onto another display, the wobble is clipped
  at the screen edge until the real window reappears.
- **No real Dock tile.** Compiz Rejuvenated has no Dock icon, so minimize shrinks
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
