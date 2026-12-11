# Retrospective: what we'd do differently if we rebuilt from scratch

Compiz Ultron (first called Combust, then Compiz Rejuvenated) grew one request at a time:
- a close effect, then open effects, then Wobbly;
- then per-effect settings;
- then 29 Compiz ports, Matrix, and a ported Incinerate.

Most of what we'd change is the order of decisions. Several choices made halfway through would have saved work if made on day one. They're listed roughly by impact.

## 1. Use version control from the first line

**What happened.** The project wasn't a git repository until the very end. Several large refactors happened with nothing to roll back to:
- the mesh renderer was generalised;
- the polygon engine and the particle system were added;
- the window capture was replaced.

Before each live test, the app's settings were exported and re-imported by hand.

**What we'd do.**
- Run `git init` before writing any code, and commit after every feature that builds and works.
- Use branches for risky refactors.
- With history, "what changed since it last looked right?" becomes `git diff` rather than reconstruction from memory.

## 2. Port from source instead of matching by eye

**What happened.** Incinerate was first rebuilt to match a reference GIF.
- The first version was written from a description and didn't match.
- Three more rounds of frame-by-frame tuning got close: lightning, then neon tube, then white-hot thread.
- In the end it was replaced by a line-for-line port of Burn-My-Windows' `incinerate.frag`. The port matched the reference at once, because it was the reference's own code.

The 29 Compiz effects, Matrix, and Burn (Compiz) went quickly. Their plugin source and settings metadata were fetched first, so options, defaults and formulas came straight from them.

**What we'd do.**
- For any request shaped like "make it like X", fetch X's source and settings schema before writing a line.
- Port exactly, then mark every deliberate departure in the docs. `Docs/COMPIZ_EFFECTS.md` has a "Where the ports differ from Compiz" list.
- Match by eye only when there's no source, as with the original Burn's flame tongues.

## 3. Settle the licence before porting anything

**What happened.** Shaders and effect logic were ported line for line from two sources:
- Burn-My-Windows, under GPL-3.0-or-later;
- Compiz's animation plugins, under GPL-2.0-or-later.

That makes this project a derivative work of both. The one asset deliberately not copied was Burn-My-Windows' letter-atlas PNG for Matrix; the app draws its own at runtime. But the ported code carries the same obligation as the image would have. The licence question was raised only after the code was written.

**What we'd do.** Decide up front:
- **Either GPL-3 the project.** GPL-3 is compatible with both sources.
- **Or don't port.** Write original effects that are only inspired by the others.

Then add the `LICENSE` file and an attribution section to the README before the first port lands.

## 4. Design the effect architecture once

**What happened.** The effect system grew by accretion:
- **Separate lists.** `CloseEffect` and `OpenEffect` are separate enums. The 29 Compiz ports live in a third catalogue, `CompizEffect`, and are mirrored into both by shared raw values.
- **Many `switch` statements.** Each new effect touches `switch`es in several files: display name, look, parameters, tuning and player.
- **Special cases in the player.** `EffectPlayer` handles Matrix's overshoot padding and Incinerate's seed and start point.
- **Packed shader settings.** Settings are squeezed into three fixed `float4` slots (`params0`, `params1`, `tint`), documented per shader. Some slots carry unrelated values: Matrix keeps the window's height in `tint.w`, and Incinerate packs a random seed and the window size into `params1`.
- **Fixed texture binding.** The second texture (Matrix's letters) is bound by checking the shader's name.

**What we'd do.**
- **One definition per effect.** A single `Effect` type declares:
  - its renderer (shader, grid mesh, polygon engine or particles);
  - its options, with defaults and ranges;
  - whether it supports close, open or both (open is reversed close, or a flag the shader reads);
  - its own settings struct.
- **No player changes.** The player stays generic, so adding an effect never touches it.
- **Typed shader settings.** Each shader gets its own settings struct, passed as a buffer or argument buffer, instead of shared packed slots.
- **Declared textures.** Extra textures (letter atlases, noise) are declared by the effect, not looked up by shader name.

## 5. Use the right window capture from day one

**What happened.**
- **First method.** The app's own windows were captured by rendering their layers (`CALayer.render(in:)`). That needs no permission.
- **The problem.** On macOS 26, translucent title bars, tab-view backgrounds and Liquid Glass controls are composited by the window server, outside the app. They came out empty, so the desktop showed through the effect. This surfaced only when a user noticed another app's colour bleeding through the tab strip.
- **The fix.** ScreenCaptureKit's own-process capture (`SCShareableContent.currentProcess`, macOS 14.4+) captures the window exactly as composited, and it also needs no permission.

**What we'd do.**
- Start with the ScreenCaptureKit capture and keep the layer render only as a fallback.
- Know its constraints from the start:
  - **It's asynchronous**, roughly 40–110 ms.
  - **A window at alpha 0 captures blank.**
  - **A window moved off every display still captures fine.** That's how the open effect and the "capture at maximized size" path work.

## 6. Put the test tooling in the repository, and automate it

**What happened.**
- **Offline renderers.** Effects were verified by rendering 12 frames through the real code and comparing contact sheets. These harnesses (`fx`, `fx2`, `fx3`) lived in a temporary folder outside the repository, so they broke whenever the source changed.
- **Live tests.** These meant screenshotting the real desktop, which is slow and fragile; the screenshot helper sometimes produced no file. It was also intrusive:
  - **Personal content.** Screenshots captured whatever else was on screen, until they were cropped.
  - **Stray clicks.** One mis-aimed synthetic click opened the Apple menu.
  - **Moved windows.** Scripted drags moved windows while the user was working.
  - **Settings.** These were changed and restored around every test.

**What we'd do.**
- **An offline test target in the repository.** It renders each effect at fixed progress values through the real shaders and mesh code, and compares against committed reference images with a tolerance.
- **Per-effect checks.**
  - The first frame of a close equals the window.
  - The last frame of a close is empty, and an open is the reverse.
  - The settings layout fits.
- **Run them on every change.** Live desktop testing is then needed only for the window-system parts: capture, overlay timing and drags. Do that in a dedicated test user account or virtual machine, not on a working desktop.

## 7. Test the main use case first

**What happened.** The app exists to animate other apps' windows, and that path needs the Accessibility permission. It was never granted, so every effect was tested on the app's own Preferences window. The cross-app path has never run end to end:
- **Watching other apps.** Accessibility observers for window creation and closing.
- **Backdrops.** Captures of what's behind another app's window when it opens.
- **The unhideable window.** The real window can't be hidden, so it shows briefly before the effect covers it.

**What we'd do.**
- Make the cross-app path work in week one, in a test account or virtual machine with permissions granted.
- Then polish effects.
- Effects tuned only on one well-behaved window may hide timing problems that only show with real apps.

## 8. Wobbly: start from Compiz's model

**What happened.**
- **First version.** Wobbly was an elastic rectangle. It felt "sticky", seemed attached to the screen corners, and jumped when dragged.
- **Second version.** It was rebuilt on Compiz's actual model, which fixed it:
  - 4×4 masses joined by springs;
  - Compiz's spring constant and friction scaling;
  - 1/600 s physics steps;
  - the grabbed point pinned while the rest settles.

**What we'd do.** Start from the Compiz model; see `Docs/WOBBLY.md`. This is really point 2 again: port the known-good model rather than approximating it.

## 9. Settings: plan for per-effect options and change

**What happened.**
- **Duration.** It began as one global value and was replaced later by a per-effect duration.
- **Incinerate.** When it became a port, its old options (Line thickness, Smoke, Sparks) disappeared. Their stored values still sit unused in users' preferences.
- **Pointer setting.** A "Start at the pointer" toggle became a "Fire starts at" menu under a new key.
- **The rename.** Renaming the app changed its bundle ID, so settings needed a one-time migration from the old domain.

**What we'd do.**
- Give every effect its own settings from the start.
- Store a settings version with a migration step, so renamed or removed options are converted or cleaned up rather than orphaned.
- Choose the final name and bundle ID early.

## 10. Compile shaders with the app

**What happened.** All Metal source is one large Swift string, `ShaderSource.metalSource`, compiled when the app launches. A single error disables every effect at once, and it only shows up when the app runs. Two examples:
- a variable named after Metal's reserved word `char`;
- a helper defined after its first use.

To catch errors earlier, a separate tool compiled the string offline before each build.

**What we'd do.** Keep shaders in `.metal` files compiled into a `.metallib` at build time, so a mistake fails the build. One environment limitation needs a plan: only the Command Line Tools were installed, not full Xcode, which is why the runtime string was used. Either install Xcode, or add a build step that runs the Metal compiler.

## 11. Smaller lessons

- **Decide colour and alpha conventions once.** Some code treats colour as premultiplied and some as straight; Burn-My-Windows ports use straight alpha internally, for instance. Write the convention down and convert at clearly marked boundaries.
- **Keep perspective-correct texturing from the start.** CPU-projected meshes first used plain clip coordinates, which warps textures on large tilted faces. Keeping `w` fixed it for every mesh effect at once.
- **Avoid one-sided exponential falloffs in shaders.** An `exp(-max(0, d))` with no matching cutoff on the other side left glows that never fully disappeared. See `EFFECT_DEVELOPMENT.md`.
- **Separate exact ports from additions.** Options added beyond the original, like Bonanza's and Incinerate's "Fire starts at", are labelled as additions in the docs. Their defaults keep the original behaviour.
