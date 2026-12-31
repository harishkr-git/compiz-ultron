# Burn-My-Windows ports

Compiz Ultron includes effects ported from
[Burn-My-Windows](https://github.com/Schneegans/Burn-My-Windows), a GNOME Shell and KDE
extension by Simon Schneegans, licensed GPL-3.0-or-later.

**Ported exactly:** the shader, the setup each effect does when it starts, the settings
and their defaults, and the ranges of its preferences dialog. Every port works both when
closing and when opening a window, as in Burn-My-Windows.

| Effect | Settings (Burn-My-Windows defaults) |
|---|---|
| Apparition | Duration 0.3 s, Randomness 0.5, Twirl intensity 5, Shake intensity 3, Suction intensity 0.75 |
| Aura Glow | 0.75 s, Start hue 0, Speed 2.5, Saturation 0.75, Edge size 0.75, Edge hardness 0.25, Blur 15, Random colour off |
| Broken Glass | 1 s, Scale 1, Gravity −1, Blow force 0.5, Shatter from pointer off |
| Doom | 1 s, Horizontal scale 10, Vertical scale 10, Pixel size 10 |
| Energize A | 2 s, Scale 1, Colour rgb(255, 200, 50) |
| Energize B | 1 s, Scale 1, Colour rgb(160, 180, 255) |
| Hexagon | 1.5 s, Scale 3, Mesh line width 2, Line colour rgba(200, 255, 255, 0.5), Glow colour rgba(20, 80, 255, 0.5), Additive blending on |
| Incinerate | See [INCINERATE.md](INCINERATE.md) |
| Matrix | 1.5 s, Letter size 20, Randomness 1, Overshoot 0.25, Trail rgb(25, 255, 89), Tip white |
| Morph | 1.5 s, Style Liquid Flow (or Melt, Pixelate), Strength 1 |
| Paint Brush | 1 s, Brush size 3 |
| Pixel Wheel | 0.3 s, Spoke count 12, Pixel size 10 |
| Pixel Wipe | 1 s, Pixel size 10 |
| Snap of Disintegration | 1.5 s, Scale 3, Colour rgb(50, 40, 35) |
| Team Rocket | 1.5 s, Animation split 0.5, Sparkle position (0, 0.5), Sparkle size 0.75, Sparkle rotation 0.33, Rotate window on |
| TV Effect | 0.4 s, Colour white |
| Venetian Blinds | 0.7 s, Slats 9, Delay 0.4, Perspective off, Pull up off |
| Wisps | 1.5 s, Scale 1, Colours rgb(255, 100, 200), rgb(100, 100, 255), rgb(100, 200, 255) |

Hexagon's colours have an alpha channel in Burn-My-Windows. Here each one is a colour
plus an opacity slider.

Broken Glass and Energize replace earlier hand-made look-alikes. A saved "Energize" open
effect becomes Energize A.

## How they're ported

`Scripts/bmw_translate.py` turns Burn-My-Windows' GLSL (`resources/shaders/*.frag` plus
`common.glsl`) into `Sources/CompizUltron/Effects/BMWShaderSource.swift`.

The structure:

- **One struct per effect.** Each effect becomes `struct Effect` in `namespace bmw::<id>`.
  GLSL's global uniforms become its members, so the effect's own functions still read
  them directly. Its functions become member functions, and `main()` becomes `run()`.
- **The common helpers are split in two.**
  - Helpers that read no uniforms are emitted once, as free functions: noise, hashes,
    easing, `tritone`, `alphaOver`, `rotate`, `whirl`.
  - The rest become members of every effect: `getEdgeMask`, `getAbsoluteEdgeMask`,
    `getBlurredInputColor`, the layer helpers.

The rules it applies:

- **Types.** `vec`/`mat` become `float`/`floatNxN`.
- **Texture reads.** `texture2D(t, uv)` becomes `t.sample(...)`. The window is read with a
  clamp-to-zero sampler, so it's transparent outside its rectangle. Images such as shards
  and dust are read with a repeating sampler, as Burn-My-Windows sets them.
- **Functions.**
  - `mod` follows GLSL's `x - y·floor(x / y)`.
  - Two-argument `atan` becomes `atan2`.
  - `lessThan` and friends are defined.
- **Swizzles.** `.st` becomes `.xy`.
- **Parameters.** `out`/`inout` parameters become references.
- **Hand fixes.** A short `HAND_FIXES` list covers what the rules can't.
  - Morph's vector `==`: GLSL compares whole vectors, Metal compares per component.
  - Morph's layer setup.

Every effect's fragment function receives:

- **buffer(0):** the app's usual uniforms, including progress.
- **buffer(1):** slot 0 holds (opening, duration, window width, window height). The
  uniforms Burn-My-Windows' setup code sets follow in shader order; `BMWShaderSource.uniforms`
  lists that order.
- **The window texture.**
- **One extra image,** when the effect uses one.

The output is clamped and premultiplied: Burn-My-Windows works in straight alpha, and the
macOS compositor expects premultiplied.

**Effect area size.** Burn-My-Windows draws some effects on an area larger than the window
(its `getActorScale`), and the shaders map that area back onto the window themselves. The
overlay here gets the same size, centred on the window:

| Effect | Area size |
|---|---|
| Apparition | 2× |
| Broken Glass | 2× |
| Snap of Disintegration | 1.2× |
| Doom | 2 × screen height ÷ window height, vertically |
| Morph | The window plus 160 pt on every side |

**Images.** `Resources/BMW/shards.png`, `dust.png` and `brush.png` are Burn-My-Windows'
own (resources/img), copied into the app's `Resources/BMW`. Matrix's letters are drawn at
runtime instead; see `MatrixFont.swift`.

## Where they differ

- **Morph** is a layered effect in Burn-My-Windows. One layer is a capture of what's
  behind the window, which melts into the window as it appears. Capturing that needs
  Screen Recording permission, so only the window layer is drawn: the window still warps
  and dissolves, over the real desktop.
- **Pixel Wipe** and **Broken Glass** (with "Shatter from pointer" on) start from where the
  pointer was when the effect began. Burn-My-Windows keeps tracking the original pointer
  position frame by frame as the window moves; ours stays fixed. For a window that isn't
  moving, the two are identical.
- **Testing:** every port was rendered offline, closing and opening, and checked to start
  and end exactly on the window. Broken Glass (open) and Snap of Disintegration (close)
  were also run live. The rest have only been checked offline.

## Licence

Burn-My-Windows' code is GPL-3.0-or-later and these ports are derived from it, so the whole app
is under [GPL-3.0-or-later](../LICENSE) too. The three images are under
[CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/). Who wrote what is in
[THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md).
