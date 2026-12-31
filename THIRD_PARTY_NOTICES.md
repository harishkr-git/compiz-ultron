# Third-party notices

Compiz Ultron is licensed under the GNU General Public License, version 3 or later (see
[LICENSE](LICENSE)). It includes work by other people, listed here with their notices. In 2026
their code was converted to Swift and Metal and changed to work on macOS. The three images are
unchanged.

File names below are inside `Sources/CompizUltron/Effects/`, unless they say otherwise.

## Burn-My-Windows

<https://github.com/Schneegans/Burn-My-Windows>

**18 effects, with their settings and setup, under GPL-3.0-or-later.** In `BMWEffect.swift`,
`BMWShaderSource.swift`, and the Matrix and Incinerate parts of `ShaderSource.swift`.

- Copyright Simon Schneegans: every effect except the four below
- Copyright Justin Garza and Simon Schneegans: Aura Glow
- Copyright Justin Garza: Team Rocket
- Copyright Kevin Langman: Morph
- Copyright Ido Greenfeld: Venetian Blinds

**Three images, under [CC-BY-4.0](https://creativecommons.org/licenses/by/4.0/).**
`shards.png`, `dust.png` and `brush.png` in `Resources/BMW/`. Copyright Simon Schneegans.

## Compiz's animation plugins

<https://github.com/compiz-reloaded>: `compiz-plugins-main`, `compiz-plugins-extra` and
`compiz-plugins-experimental`

**24 effects, under GPL-2.0-or-later, used here under version 3.** In `CompizEffect.swift`,
`CompizMeshEffects.swift`, `PolygonEffects.swift` and `ParticleBurnOverlay.swift`.

- Copyright (C) 2006 Erkin Bahceci
- Copyright (C) 2006 Dennis Kasprzyk: the particle system
- Copyright (C) 2008 Kevin DuBois: Blinds, Bonanza, Helix and Shatter
- Based on the Wobbly and Minimize plugins by David Reveman

The original files also credit Mike Slegeir (hexagon tessellator), Tomasz Kołodziejski (Fold and
Skewer), Florencio Guimaraes (Beam-Up), Carlo Palma (Airplane) and code first written by
Mark J. Kilgard.

## animationjc

<https://github.com/Eignar17/animationjc-compiz-0.8>, brought to Compiz 0.8 by Eignar17 from the
plugin of the same name in Compiz 0.9

**5 effects, under GPL-2.0-or-later, used here under version 3.** Black Hole, Flicker, Ghost,
Popcorn and Raindrop, in `CompizMeshEffects.swift`.

The plugin's own files carry no notice. Compiz 0.9's copyright file (`debian/copyright`) covers
them together with its other plugins, under GPL-2.0-or-later, and names Jay Catherwood (2010)
among the copyright holders.

## Compiz's wobbly plugin

<https://github.com/compiz-reloaded/compiz>, `plugins/wobbly.c`

**The physics of the wobbly windows**, in `WobblyMesh.swift`. Written by David Reveman, with the
spring model by Kristian Høgsberg, under this licence:

```
Copyright © 2005 Novell, Inc.

Permission to use, copy, modify, distribute, and sell this software
and its documentation for any purpose is hereby granted without
fee, provided that the above copyright notice appear in all copies
and that both that copyright notice and this permission notice
appear in supporting documentation, and that the name of
Novell, Inc. not be used in advertising or publicity pertaining to
distribution of the software without specific, written prior permission.
Novell, Inc. makes no representations about the suitability of this
software for any purpose. It is provided "as is" without express or
implied warranty.

NOVELL, INC. DISCLAIMS ALL WARRANTIES WITH REGARD TO THIS SOFTWARE,
INCLUDING ALL IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS, IN
NO EVENT SHALL NOVELL, INC. BE LIABLE FOR ANY SPECIAL, INDIRECT OR
CONSEQUENTIAL DAMAGES OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS
OF USE, DATA OR PROFITS, WHETHER IN AN ACTION OF CONTRACT,
NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF OR IN CONNECTION
WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
```
