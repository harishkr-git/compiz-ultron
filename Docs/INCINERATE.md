# How the Incinerate effect was built

Incinerate is a close effect modeled on Burn-My-Windows' effect of the same
name. A thin, jagged, white-hot line starts where you clicked the close
button and sweeps across the window, burning it away. It leaves a short
trail of smoke, sparks and ash behind it.

> **Update: Incinerate is now a direct port.** The current
> `incinerateFragment` is Burn-My-Windows' own `incinerate.frag`, ported
> line for line to Metal, with its helpers from `common.glsl` (`simplex2D`,
> `simplex2DFractal`, `tritone`, `alphaOver`, the edge masks). It has BMW's
> five settings with BMW's defaults: duration 2 s, scale 1.0, turbulence 0.3,
> colour rgb(255, 180, 127), and where the fire starts. BMW's "use
> pointer" switch is replaced by a "Fire starts at" menu. Its default,
> Pointer, is BMW's: the burn starts at the pointer and follows it every
> frame, clamped to the window. "Random edge (Burn-My-Windows)" is BMW's
> switch-off behaviour. Its formula nearly always picks the top or left edge
> (only about 1 in 8 lands on the right or bottom), so it looked no
> different from a close-button start. The other choices are additions:
> "Random edge" (every edge equally likely), Centre, the four edges and the
> four corners. It also works as an open effect, the
> window burning into view, as in BMW. A Smoke slider (0–3, also an
> addition) scales how thick BMW's smoke trail is: 1 is BMW's own amount,
> and the default is 1.5, slightly smokier. The embers stay at BMW's amount.
> The rest of this page describes the
> earlier hand-tuned version and the method behind it, which still applies
> to effects with no source to port.

It took two attempts. The first one guessed at the look and was wrong. The
second matched the reference because it was built and checked frame by
frame against it. This page records what made the difference, so the next
effect modeled on a reference starts from the second approach.

Code: `incinerateFragment` in `Sources/CompizUltron/Effects/ShaderSource.swift`.
General shader and testing lessons are in
[`EFFECT_DEVELOPMENT.md`](EFFECT_DEVELOPMENT.md).

## 1. Look at the reference before writing any shader

The first version was written from a text description of Burn-My-Windows'
shader source, without ever looking at the GIF. It burned outward from the
middle of the window as a wide orange blob. The real effect looks nothing
like that.

What fixed it was pulling frames out of the GIF and studying them:

```sh
python3 -c "
from PIL import Image
im = Image.open('incinerate.gif')
for k, f in enumerate((0.05, 0.2, 0.32, 0.44, 0.56, 0.68, 0.8, 0.92)):
    im.seek(int(im.n_frames * f)); im.convert('RGB').save(f'frame{k}.png')
"
```

Put those frames on one contact sheet to see the whole timeline, then crop
and enlarge one mid-burn frame to see the edge up close. A source-code
summary gave the ingredients (radial field, noise, scorch, smoke). Only the
frames showed the proportions: how thin the line is, how quickly the window
disappears behind it, and how long the smoke lasts.

What the frames showed:

| Feature | In the reference |
|---|---|
| Start point | The close button (top-right on GNOME) |
| Front | A ragged arc spreading out from that point |
| Burning line | Very thin (about 1% of the window width), white-hot core with an orange fringe. Brightness varies along its length, with gaps and small flame tongues |
| Behind the line | The window is gone immediately. A short trail of grey smoke, small sparks, and ash flakes that are still glowing when first shed |
| Ahead of the line | The window is intact apart from a narrow brown scorch |
| Timing | The burn is over by about two-thirds of the clip; the rest is the smoke fading out |

## 2. Start where the user clicked

The reference starts at the close button, so the shader needs to know where
that is. Two inputs were added to the uniforms every effect receives
(`EffectUniforms.swift` and the `Uniforms` struct in `ShaderSource.swift`):

- `startPos`: the ignition point in window UV, with (0,0) at the window's
  top-left.
- `aspect`: the window's width divided by its height.

`OverlayWindow.ignitionPoint(in:)` sets `startPos`. It uses the cursor
position if the cursor is on the window or its title bar, which means the
user just clicked the close button. For a keyboard close (Cmd+W) it falls
back to where macOS draws the close button, at the top-left. The hit area
includes 40pt above the frame, because some callers pass the content rect,
which excludes the title bar.

`aspect` keeps distances round on screen. Window UV runs 0 to 1 on both
axes, so on a non-square window a plain `length(wUV - startPos)` draws an
ellipse and stretches the noise along the long side. Multiplying by
`float2(u.aspect, 1)` measures everything in window-height units.

## 3. How the shader is put together

### The burn field

```
r     = distance from startPos / distance to the farthest corner   (0..1)
tear  = broad wobble (fbm at 3x, amplitude 0.3) + fine tear (fbm at 10x, amplitude 0.05)
field = r + tear * min(1, r * 8)
dist  = field - front            // > 0 not burned yet, < 0 burned
```

- Dividing by the distance to the farthest corner means the front reaches
  the last corner at the same point in the animation wherever the click
  was.
- `min(1, r * 8)` fades the noise in over the first eighth of the radius.
  Without it, noise near the click lights up separate spots at the start,
  instead of one connected arc growing from the click.
- The noise is sampled in fixed window coordinates (`q`), so the tear
  pattern stays still on the window while the front moves through it.

### Timing margins

`front = progress * 1.62 - 0.12`. The field stays within about [0, 1.14].
The two margins guarantee a seamless hand-off at each end:

- **Progress 0:** every pixel is at least 0.12 ahead of the front. At that
  distance the scorch, glow and sparks are all effectively zero, so the
  first frame is identical to the window.
- **Progress 1:** the front has passed the farthest corner by more than the
  smoke trail's length (0.3). Every layer is fully transparent before the
  overlay is torn down, so nothing pops.

The first version started the front at -0.25, so nothing visibly happened
for the first ~15% of the duration. -0.12 is the tightest start that still
leaves no visible difference at progress 0.

### Layers, back to front

Every layer is premultiplied and composited with a small `over()` helper.

1. **Window:** cut off sharply at `dist = 0`. Just ahead of the line it is
   darkened brown (`exp(-ahead / 0.025)`) and shimmers slightly from heat.
2. **Smoke:** only behind the line, fading out within 0.3. It rises
   (vertical scroll over time) and has fine grain so it reads as ash haze,
   not a smooth fog.
3. **Ash flakes:** small rotated dark squares on a grid that scrolls
   upward, shown only in a band just behind the line. Fresh ones glow
   orange and cool to dark grey within 0.035.
4. **Burning line:** a white-hot core, an orange glow, and flickering
   tongues that lick back over the burned side. Brightness varies along the
   line (`patchy`). The heat value maps through `fireRamp` (white-hot → a
   light version of the Fire colour setting → the colour → dark → black).
5. **Sparks:** sparse, twinkling, rising dots near the line, added on top.

### The one-sided-decay trap

`EFFECT_DEVELOPMENT.md` describes a bug where `exp(-max(0, dist) * k)`
leaves a permanent overlay over everything the effect has passed through.
Every band in this shader avoids it in one of two ways:

- **Two-sided falloff:** `exp(-abs(dist) / w)`, or a product of an "ahead"
  term and a "behind" term (`exp(-behind / a) * exp(-ahead / b)`). Either
  way the value goes to zero on both sides of the line.
- **Explicit gating:** the band is multiplied by something that is exactly
  zero on the wrong side. The scorch uses `step(0, dist)`; the smoke and
  flakes use `smoothstep(0, ε, behind)`.

## 4. Tuning: what each round fixed

Each round meant rendering frames, comparing them with the GIF frames, and
changing a few constants.

| Round | What it looked like | Change |
|---|---|---|
| 1 | Ragged front, but thin and zig-zaggy, like lightning. Smoke barely visible. Nothing happened for the first ~15% | Fine tear frequency 18 → 10, amplitude 0.08 → 0.05. Stronger smoke with grain. Front starts at -0.12 instead of -0.25 |
| 2 | An even, saturated yellow stroke, like a neon tube | Narrower glow (0.035 → 0.025) and core (0.009 → 0.007). Heat curve pushed toward white. Brightness variation along the line raised from 0.55–1 to 0.25–1 |
| 3 | A white-hot thread with an orange fringe and broken, uneven brightness, matching the GIF | Added glowing ash flakes that cool to dark, like the burning bits in the reference |

Getting the line right mattered most. It is the brightest thing on screen,
and its width and evenness decide whether it reads as burning paper or as
an electrical effect.

## 5. Testing: render offline instead of racing screenshots

`Scripts/shot.sh` takes about 1.3s per screenshot here, longer than the
whole effect at default settings. Timing a screenshot to land mid-burn is
mostly luck. The step that made tuning fast was rendering frames offline:

1. Copy `ShaderSource.swift` into a scratch directory, next to a small
   `main.swift`. Swift only allows top-level code in a file named
   `main.swift`.
2. Compile `ShaderSource.metalSource` with `device.makeLibrary(source:)`.
   This also checks the embedded Metal code, which `swift build` does not:
   it's only a string until the app compiles it at runtime, and one error
   there breaks every effect.
3. Load a test image: the window cropped from the GIF's first frame.
4. Render `incinerateFragment` into an offscreen texture at fixed progress
   values (0, 0.1, 0.25 … 1), with `startPos` at the same close button as
   the GIF. Lay the frames over a dark background and compare them side by
   side with the GIF frames.
5. Check both ends numerically. At progress 0 the frame should match the
   source to within 1 level of rounding. At progress 1 the alpha should be
   0 everywhere.

Then confirm in the real app. Run the green-screen test from
`EFFECT_DEVELOPMENT.md` and do a **real** mouse click on the Preferences
close button, posting `CGEvent`s from a tiny Swift tool. Clicking through
AppleScript (`click button 4 of window …`) does not move the mouse, so it
only tests the keyboard fallback, not the start-at-the-click path.

## 6. Notes

- **Duration:** the reference runs about 1.8s. Incinerate now has its own
  Duration setting, defaulting to 1.4s. Its other adjustments are Fire
  colour, Line thickness, Smoke and Sparks.
- **macOS vs GNOME:** on macOS the close button is top-left, so the default
  sweep runs from the top-left. That is the mirror image of the GNOME GIF,
  which is correct.
