# Compiz effect ports

Compiz Ultron includes 29 open/close effects ported from Compiz's animation plugins.
Each one has exactly the options its plugin's metadata defines, with the same
defaults and ranges, plus a per-effect Duration. Every effect is written as a
close effect. As in Compiz, opening a window plays the same effect in reverse.
That is why every port appears in both the Close and the Open menu, and each
menu keeps its own settings.

Code: `Sources/CompizUltron/Effects/CompizEffect.swift` (the catalogue and its
options), `CompizMeshEffects.swift` (grid models), `PolygonEffects.swift`
(polygon engine) and `ParticleBurnOverlay.swift` (particles).

## Sources

| Plugin | Repository | Effects |
|---|---|---|
| animation (core) | compiz-reloaded/compiz-plugins-main | Fade, Wave, Horizontal Folds, Roll Up, Magic Lamp (Compiz), Vacuum |
| animationaddon | compiz-reloaded/compiz-plugins-extra | Burn (Compiz), Explode, Leaf Spread, Domino, Razr, Skewer, Fold, Glide 3 |
| animationsim | compiz-reloaded/compiz-plugins-experimental (`simple-animations`) | Fly In, Rotate In, Bounce, Expand, Expand Piecewise, Sheet |
| animationplus | compiz-reloaded/compiz-plugins-experimental (`extra-animations`) | Bonanza, Helix, Blinds, Shatter |
| animationjc | github.com/Eignar17/animationjc-compiz-0.8 (third-party 0.8 port; not in the official repositories) | Black Hole, Flicker, Ghost, Popcorn, Raindrop |

## Renderers

- **Grid models (`CompizMesh`).** A grid of points over the window, moved the
  way the plugin's model step moves them. Some effects draw several copies of
  that grid: Flicker draws the window plus four shifted copies, and Popcorn
  draws the window plus five copies that pop off it.
- **Polygon engine (`PolygonAnimation`).** A port of animationaddon's
  `polygon.c`. It cuts the window into rectangles, hexagons or glass shards,
  which can be extruded to a thickness. Each piece has its own final offset,
  rotation axis, pivot and angle, and its own move and fade timing. The step
  functions are the plugin's own: linear, decelerating, Skewer's quadratic and
  Fold's hinge.
- **Particles (`ParticleBurnOverlay`).** Burn and Bonanza use Compiz's particle
  system, with the same spawning, update and blend modes.

Compiz's frame is used throughout: window pixels with y pointing down, z in
screen-width units, and the camera 0.866 screen widths away. Results are
converted to AppKit points at the end, so z offsets keep the same proportion of
the camera distance. Texturing is perspective-correct: `w` is kept when
projecting, so large tilted faces don't warp.

## Where the ports differ from Compiz

- **Durations.** Compiz sets one duration per event, 150–200 ms by default.
  Compiz Ultron gives each effect its own duration instead, and picks the defaults
  itself.
- **End fade.** Some effects change no opacity in Compiz, so the window simply
  vanishes on the last frame. Here they fade out over the last 10% instead:
  Wave, Horizontal Folds, Roll Up, Magic Lamp, Vacuum, Sheet, Rotate In, Expand
  Piecewise, Black Hole and Raindrop. Fly In and Bounce do the same when their
  Fade option is off.
- **Roll Up.** Compiz offers it only for window shading. Here the window rolls
  up into its title bar (28 pt) and then fades.
- **Bounce.** Compiz's progress state machine only works while progress goes
  up. Here it's a clean spring that keeps its options: from Minimum Size, past
  Maximum Size, then Bounces, each half the size of the last.
- **Ghost.** The waves and the loss of colour build up with progress, so the
  first frame matches the real window. Compiz applies them from the first
  frame.
- **Flicker.** The whole stack fades with progress, so a close actually ends
  with the window gone.
- **Sheet.** On macOS there's no parent window, so the sheet slides into the
  top centre of the screen. "Starting percent" is taken as the target's width,
  as a percentage of the window's width.
- **Magic Lamp and Vacuum.** As in Compiz for open/close, the window pours into
  the pointer. The target is 4 pt tall and "Start width" wide, and it follows
  the pointer when "Follow the pointer" (`moving_end`) is on.
- **Automatic direction.** Domino, Razr and Burn point away from the pointer,
  using Compiz's `getActualAnimDirection` rule.
- **Bonanza.** The "Particle size" option sets the particle size. Compiz
  defines the option but hard-codes 5. Bonanza also has an option Compiz
  doesn't, "Fire starts at": Centre (Compiz's behaviour, the default),
  Cursor (where the close was clicked, like Incinerate), an edge or a
  corner. The ring grows until it reaches the farthest corner. Off-centre
  starts skip any part of the ring that lies outside the window, instead of
  piling sparks along the edge.
- **Particle sprite.** Compiz uses a 32×32 texture for its particles; it's
  replaced here by a soft round falloff.
- **Omitted options.** The `*_zoom_to_taskbar` options affect minimize only, so
  they're left out.
- **Another app's window opening with Burn (Compiz) or Bonanza.** These two
  don't cover the real window with a backdrop. For another app's window, the
  real window can show behind the effect while it opens.

## Licence

The plugins are GPL-2.0-or-later. The ports are used under version 3, with the rest of the app
(see [LICENSE](../LICENSE)). Who wrote what is in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
