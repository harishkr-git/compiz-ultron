/// The effect shaders, compiled at runtime via `MTLDevice.makeLibrary(source:options:)`.
///
/// They're embedded as a string rather than built offline as a .metallib
/// because the offline Metal shader compiler (`xcrun metal`/`metallib`)
/// ships only with Xcode.app, not the Command Line Tools this project
/// is built with. Runtime MSL compilation is a normal part of the Metal
/// framework and needs nothing beyond the OS, so this works everywhere.
enum ShaderSource {
    static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    // MARK: - Shared types

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
    };

    // Layout must match Swift's EffectUniforms (16-byte aligned).
    struct Uniforms {
        float progress;      // 0 (start) ... 1 (finished)
        float seed;          // randomizes the effect so repeated plays don't look identical
        float2 windowOrigin; // where the real window starts within this canvas's 0...1 UV space
        float2 windowSize;   // how big the real window is in that same UV space
        float2 startPos;     // ignition point in window UV (0,0 = window's top-left)
        float aspect;        // window width / height, for round distances in window UV
        float4 params0;      // the effect's adjustments; each shader documents its slots
        float4 params1;
        float4 tint;         // the effect's colour adjustment, if it has one
    };

    // MARK: - Vertex stage (fullscreen quad, no vertex buffer needed)

    vertex VertexOut effectVertex(uint vertexID [[vertex_id]]) {
        const float2 positions[4] = {
            float2(-1.0, -1.0), float2(1.0, -1.0), float2(-1.0, 1.0), float2(1.0, 1.0)
        };
        const float2 uvs[4] = {
            float2(0.0, 1.0), float2(1.0, 1.0), float2(0.0, 0.0), float2(1.0, 0.0)
        };
        VertexOut out;
        out.position = float4(positions[vertexID], 0.0, 1.0);
        out.uv = uvs[vertexID];
        return out;
    }

    // MARK: - Helpers

    static inline float hash(float2 p) {
        float3 p3 = fract(float3(p.x, p.y, p.x) * 0.13);
        p3 += dot(p3, p3.yzx + 3.333);
        return fract((p3.x + p3.y) * p3.z);
    }

    static inline float valueNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float a = hash(i);
        float b = hash(i + float2(1.0, 0.0));
        float c = hash(i + float2(0.0, 1.0));
        float d = hash(i + float2(1.0, 1.0));
        float2 u = f * f * (3.0 - 2.0 * f);
        return mix(a, b, u.x) + (c - a) * u.y * (1.0 - u.x) + (d - b) * u.x * u.y;
    }

    /// Four-octave fractal noise — a single `valueNoise` tap reads as a flat
    /// wavy line; stacking several scales (each one finer and quieter than
    /// the last) is what makes the burn front and the flame's own body read
    /// as turbulent licking fire instead of a smooth gradient blob.
    static inline float fbm(float2 p) {
        float value = 0.0;
        float amp = 0.5;
        for (int i = 0; i < 4; i++) {
            value += amp * valueNoise(p);
            p = p * 2.03 + float2(37.1, 91.7);
            amp *= 0.55;
        }
        return value;
    }

    /// A fire palette in a chosen colour: white-hot → a light version of
    /// `tint` → `tint` → a dark version → black. t = 0 is the hottest.
    static inline float3 fireRamp(float t, float3 tint) {
        t = clamp(t, 0.0, 1.0);
        float3 white = float3(1.0, 0.96, 0.86);
        float3 light = mix(tint, float3(1.0, 0.95, 0.75), 0.5);
        float3 dark = tint * float3(0.45, 0.27, 0.27);
        if (t < 0.25) { return mix(white, light, t / 0.25); }
        if (t < 0.5)  { return mix(light, tint, (t - 0.25) / 0.25); }
        if (t < 0.75) { return mix(tint, dark, (t - 0.5) / 0.25); }
        return mix(dark, float3(0.0), (t - 0.75) / 0.25);
    }

    /// Window-relative UV: (0,0)...(1,1) exactly covers the real window,
    /// and extends outside that range into the padded margin around it —
    /// that margin is where flame/sparkle/shards are allowed to spill into.
    static inline float2 windowUV(float2 canvasUV, constant Uniforms &u) {
        return (canvasUV - u.windowOrigin) / u.windowSize;
    }

    static inline bool insideWindow(float2 wUV) {
        return all(wUV >= 0.0) && all(wUV <= 1.0);
    }

    // MARK: - Close effects

    /// Premultiplied "over": paints `rgb` at opacity `a` on top of `dst`.
    static inline float4 over(float4 dst, float3 rgb, float a) {
        return float4(rgb * a, a) + dst * (1.0 - a);
    }

    /// The window burns from the bottom up: a ragged line of fire crawls
    /// upward, eating the window away beneath it. Above the line, flame
    /// tongues lick upward (white-hot at the base, through yellow and orange
    /// to red tips, with gaps between them), the window is scorched brown
    /// and shimmers with heat, embers drift up out of the flames, and light
    /// smoke rises above the tips.
    ///
    /// Adjustments: params0 = (flame height, embers 0...1, smoke 0...1, -),
    /// tint = fire colour.
    fragment float4 burnFragment(VertexOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  sampler samp [[sampler(0)]],
                                  constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        if (!insideWindow(wUV)) {
            return float4(0.0);
        }

        float h = 1.0 - wUV.y;                          // 0 at the window's bottom, 1 at its top
        float2 q = float2(wUV.x * u.aspect, h);         // window-height units: noise isn't stretched
        float2 seed = float2(u.seed * 0.173, u.seed * 0.091);
        float time = u.progress * 3.0;

        // The burn line: rises from just below the window to past its top by
        // progress 0.85, ragged and slowly churning. `dist` is how far a
        // point is above it (< 0: already burned away).
        float front = u.progress * 1.5 - 0.17;
        float edge = front + (fbm(q * float2(4.0, 2.0) + seed + float2(0.0, time * 0.4)) - 0.5) * 0.15;
        float dist = h - edge;
        float above = max(dist, 0.0);

        // Fire layers fade in over the first few percent (so progress 0 is
        // the untouched window) and out over the last stretch (so nothing is
        // left when the overlay goes away).
        float life = smoothstep(0.0, 0.08, u.progress) * (1.0 - smoothstep(0.85, 1.0, u.progress));

        // Window: shimmering with heat and scorched brown just above the
        // line, charred black right at it, gone below it.
        float heatZone = exp(-above / 0.12) * step(0.0, dist) * life;
        float2 shimmer = float2(fbm(q * 18.0 + seed + float2(0.0, -time * 2.5)) - 0.5, 0.0) * 0.012 * heatZone;
        float4 src = tex.sample(samp, clamp(wUV + shimmer, 0.0, 1.0));
        float scorch = exp(-above / 0.05) * step(0.0, dist) * life;
        float charred = exp(-above / 0.012) * step(0.0, dist) * life;
        float3 windowRGB = mix(src.rgb, float3(0.18, 0.08, 0.02), scorch * 0.7);
        windowRGB = mix(windowRGB, float3(0.03, 0.02, 0.015), charred * 0.85);
        float windowA = src.a * smoothstep(0.0, 0.008, dist);
        float4 color = float4(windowRGB * windowA, windowA);

        // Smoke: soft, rising, translucent, above the flame tips only.
        float smokeN = fbm(q * 3.0 + seed + float2(0.0, -time * 0.9));
        float smokeBand = smoothstep(0.12, 0.3, dist) * exp(-max(dist - 0.3, 0.0) / 0.25);
        float smokeA = smokeBand * smoothstep(0.35, 0.8, smokeN) * 0.6 * u.params0.z * life;
        color = over(color, float3(0.2, 0.18, 0.17), smokeA);

        // Flames: an upward-scrolling noise field thinned out with height,
        // so only its peaks reach high — those are the tongues. They hug
        // the line just below it too, and are gone a short way behind it.
        float flameN = fbm(float2(q.x * 9.0, dist * 3.0 - time * 2.6) + seed);
        float flameN2 = fbm(float2(q.x * 20.0, dist * 6.0 - time * 4.2) + seed + 11.0);
        float flameHeight = u.params0.x;
        // Squaring the broad noise exaggerates its peaks into separate tall
        // tongues with dark gaps between them.
        float body = flameN * flameN * 2.0 + flameN2 * 0.45 - 0.35 - dist / flameHeight;
        // A glow along the line itself, hotter in some stretches than others.
        float glowVar = fbm(float2(q.x * 5.0, time * 0.8) + seed + 23.0);
        float base = exp(-abs(dist) / 0.018) * (0.25 + 0.5 * glowVar);
        float behind = smoothstep(-0.035, 0.0, dist);                // flames die out just below it
        float heat = clamp((body + base) * behind, 0.0, 1.2) * life;
        float flameA = smoothstep(0.06, 0.35, heat);
        float3 flameRGB = fireRamp(clamp(1.15 - heat * 1.1, 0.0, 1.0), u.tint.rgb);
        color = over(color, flameRGB, flameA);

        // A thin, glowing red-orange rim where the window is burning away.
        float rim = exp(-abs(dist) / 0.006) * life;
        color.rgb += u.tint.rgb * rim * 0.8;
        color.a = max(color.a, rim * 0.8);

        // Embers: sparse, twinkling, rising out of the flames and drifting
        // sideways a little as they go.
        float2 emberP = q * float2(26.0, 20.0) + float2(sin(time * 2.0 + q.y * 9.0) * 0.4, -time * 6.0) + seed;
        float emberRand = hash(floor(emberP) + 5.3);
        float emberShape = 1.0 - smoothstep(0.04, 0.2, length(fract(emberP) - 0.5));
        float emberBand = smoothstep(0.0, 0.05, dist) * exp(-above / 0.3);
        float twinkle = 0.55 + 0.45 * sin(time * 20.0 + emberRand * 50.0);
        float emberA = step(1.0 - 0.14 * u.params0.y, emberRand) * emberShape * emberBand * twinkle * life;
        color.rgb += fireRamp(0.2 + 0.3 * fract(emberRand * 17.0), u.tint.rgb) * emberA;
        color.a = max(color.a, emberA);

        return color; // premultiplied
    }

    static inline float2 rotate2(float2 v, float a) {
        float c = cos(a);
        float s = sin(a);
        return float2(v.x * c - v.y * s, v.x * s + v.y * c);
    }

    /// Compiz's "Beam Up": the window splits into columns that each narrow
    /// into a bright beam and stretch upward off the window, at slightly
    /// different times. Needs the `.rising` canvas padding above the window.
    ///
    /// Adjustments: params0 = (beams across, rise height in window heights,
    /// -, -), tint = beam colour.
    fragment float4 beamUpFragment(VertexOut in [[stage_in]],
                                    texture2d<float> tex [[texture(0)]],
                                    sampler samp [[sampler(0)]],
                                    constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        if (wUV.x < 0.0 || wUV.x > 1.0 || wUV.y > 1.0) {
            return float4(0.0);
        }

        float columns = max(u.params0.x, 1.0);
        float column = floor(wUV.x * columns);
        float across = fract(wUV.x * columns) - 0.5;   // -0.5 ... 0.5 across this column
        float delay = hash(float2(column, u.seed)) * 0.35;
        float t = clamp((u.progress - delay) / 0.65, 0.0, 1.0);

        // The column squeezes into a beam narrower than itself...
        float halfWidth = 0.5 - 0.42 * smoothstep(0.0, 0.6, t);
        // ...while its content stretches upward, its bottom edge rising.
        float rise = t * t * u.params0.y;  // in window heights
        float stretch = 1.0 + 1.8 * t;
        float bottom = 1.0 - rise;
        float srcY = (wUV.y - (bottom - stretch)) / stretch;
        if (srcY < 0.0 || srcY > 1.0) {
            return float4(0.0);
        }
        float fade = (1.0 - smoothstep(0.55, 1.0, t)) * mix(1.0, smoothstep(0.0, 0.35, srcY), t);
        float3 beamColor = u.tint.rgb;

        // A soft halo around the beam, outside the content itself.
        if (abs(across) > halfWidth) {
            float halo = exp(-(abs(across) - halfWidth) / 0.12) * smoothstep(0.1, 0.5, t) * 0.45 * fade;
            return float4(beamColor * halo, halo);
        }
        float srcX = (column + 0.5 + across / (2.0 * halfWidth)) / columns;
        float4 src = tex.sample(samp, float2(srcX, srcY));

        // Tint toward a pale blue-white beam, brightest down its core; the
        // top of each beam is softer than its base.
        float core = exp(-abs(across) / max(halfWidth * 0.5, 0.001)) * smoothstep(0.0, 0.4, t);
        float3 rgb = mix(src.rgb, beamColor, smoothstep(0.05, 0.5, t) * 0.75) + beamColor * core;
        float alpha = src.a * fade;
        return float4(min(rgb, 1.0) * alpha, alpha);
    }

    /// Adjustments: params0 = (shards across, spread, -, -).
    fragment float4 brokenGlassFragment(VertexOut in [[stage_in]],
                                         texture2d<float> tex [[texture(0)]],
                                         sampler samp [[sampler(0)]],
                                         constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        float cells = max(floor(u.params0.x), 1.0);

        // Which shard currently covers this output pixel: start from this
        // pixel's own grid cell, estimate that shard's flight offset, then
        // reverse it to find where its content originally came from. This
        // (not a static per-cell lookup) is what lets a shard's pixels
        // actually travel across the canvas — including out past the
        // window's own edges into the padding — instead of just shrinking
        // in place.
        float2 cellID = floor(wUV * cells);
        float2 rand = float2(hash(cellID + u.seed), hash(cellID + u.seed + 91.7));
        float2 dir = normalize(rand - 0.5 + 0.0001);
        float delay = hash(cellID * 1.37 + u.seed) * 0.35;
        float localT = clamp((u.progress - delay) / max(0.0001, 1.0 - delay), 0.0, 1.0);
        float2 offset = dir * localT * localT * u.params0.y;
        float rot = (rand.x - 0.5) * localT * 3.0;

        float2 originalWUV = wUV - offset;
        float2 origCellID = floor(originalWUV * cells);
        bool sameCell = all(abs(origCellID - cellID) < 0.5);

        float2 origLocal = fract(originalWUV * cells);
        float2 centered = origLocal - 0.5;
        float c = cos(-rot);
        float s = sin(-rot);
        float2 unrotated = float2(centered.x * c - centered.y * s, centered.x * s + centered.y * c);
        float2 sampleLocal = unrotated + 0.5;
        bool inCellBounds = all(sampleLocal >= 0.0) && all(sampleLocal <= 1.0);

        float2 sampleUV = (origCellID + sampleLocal) / cells;
        bool sampleInsideWindow = insideWindow(sampleUV);

        if (!sameCell || !inCellBounds || !sampleInsideWindow) {
            return float4(0.0);
        }

        float4 src = tex.sample(samp, sampleUV);
        float edgeDist = min(min(origLocal.x, 1.0 - origLocal.x), min(origLocal.y, 1.0 - origLocal.y));
        float crack = smoothstep(0.0, 0.03, edgeDist);
        float fade = 1.0 - localT;

        float3 rgb = src.rgb * mix(0.3, 1.0, crack);
        float alpha = src.a * fade;
        return float4(rgb * alpha, alpha);
    }

    /// Adjustments: params0 = (blocks across at the end, -, -, -).
    fragment float4 pixelateDissolveFragment(VertexOut in [[stage_in]],
                                              texture2d<float> tex [[texture(0)]],
                                              sampler samp [[sampler(0)]],
                                              constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        if (!insideWindow(wUV)) {
            return float4(0.0);
        }

        float pixelCount = mix(400.0, max(u.params0.x, 1.0), u.progress);
        float2 cellIndex = floor(wUV * pixelCount);
        float2 cell = cellIndex / pixelCount;
        float4 src = tex.sample(samp, cell + 0.5 / pixelCount);

        float rnd = hash(cellIndex + u.seed);
        float threshold = u.progress * 1.2;
        float alive = step(rnd, 1.0 - threshold + 0.05);

        float alpha = src.a * alive;
        return float4(src.rgb * alpha, alpha);
    }

    // MARK: - Open effects

    /// Adjustments: tint = glow colour.
    fragment float4 energizeFragment(VertexOut in [[stage_in]],
                                      texture2d<float> tex [[texture(0)]],
                                      sampler samp [[sampler(0)]],
                                      constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        bool inside = insideWindow(wUV);
        float4 src = inside ? tex.sample(samp, wUV) : float4(0.0);

        float2 p = wUV * 10.0 + u.seed * 7.0;
        float n = valueNoise(p) * 0.6 + valueNoise(p * 2.7 + 3.0) * 0.4;

        // Reveal front travels bottom -> top; same safety margins as the
        // burn front, so progress 0 is fully hidden and progress 1 is fully
        // revealed everywhere, regardless of noise.
        float front = u.progress * 1.45 - 0.3;
        float dist = wUV.y - front + (n - 0.5) * 0.3;

        float edgeWidth = 0.1;
        float revealed = 1.0 - smoothstep(-edgeWidth, edgeWidth, dist);
        float glow = 1.0 - smoothstep(0.0, edgeWidth, abs(dist));

        float3 baseColor = inside ? src.rgb : float3(0.0);
        float3 outRGB = baseColor + u.tint.rgb * glow;

        float textureAlpha = inside ? src.a * revealed : 0.0;
        float glowAlpha = glow * 0.9; // allowed to bleed past the window edges too
        float alpha = max(textureAlpha, glowAlpha);

        return float4(outRGB * alpha, alpha);
    }

    /// Adjustments: params0 = (blocks across at the start, -, -, -).
    fragment float4 dissolveInFragment(VertexOut in [[stage_in]],
                                        texture2d<float> tex [[texture(0)]],
                                        sampler samp [[sampler(0)]],
                                        constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        if (!insideWindow(wUV)) {
            return float4(0.0);
        }

        float4 src = tex.sample(samp, wUV);

        float pixelCount = mix(max(u.params0.x, 1.0), 300.0, u.progress);
        float2 cellIndex = floor(wUV * pixelCount);
        float2 cell = cellIndex / pixelCount;
        float4 blocky = tex.sample(samp, cell + 0.5 / pixelCount);
        float4 result = mix(blocky, src, u.progress);

        float rnd = hash(cellIndex + u.seed);
        // Margins so progress 0 is fully hidden and progress 1 is fully
        // revealed regardless of rnd's value.
        float threshold = clamp(u.progress * 1.15 - 0.05, 0.0, 1.0);
        float alive = step(rnd, threshold);

        float alpha = result.a * alive;
        return float4(result.rgb * alpha, alpha);
    }

    // MARK: - Matrix (Burn-My-Windows)

    // hash22 from Burn-My-Windows' common.glsl.
    static inline float2 bmwHash22(float2 p) {
        float3 p3 = fract(float3(p.xyx) * float3(0.1031, 0.1030, 0.0973));
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.xx + p3.yz) * p3.zy);
    }

    static inline float bmwEdgeMask(float2 uv, float2 maxUV, float fadeWidth) {
        float mask = 1.0;
        mask *= smoothstep(0.0, 1.0, clamp(uv.x / fadeWidth, 0.0, 1.0));
        mask *= smoothstep(0.0, 1.0, clamp(uv.y / fadeWidth, 0.0, 1.0));
        mask *= smoothstep(0.0, 1.0, clamp((maxUV.x - uv.x) / fadeWidth, 0.0, 1.0));
        mask *= smoothstep(0.0, 1.0, clamp((maxUV.y - uv.y) / fadeWidth, 0.0, 1.0));
        return mask;
    }

    /// A port of Burn-My-Windows' "Matrix" (resources/shaders/matrix.frag):
    /// columns of flickering letters rain down the window; behind each drop
    /// the window fades away (close) or appears (open). The canvas is the
    /// window plus Overshoot / 2 above and below, as BMW stretches its actor.
    ///
    /// Adjustments: params0 = (letter size pt, randomness, overshoot,
    /// opening 0/1), params1 = (tip colour, duration s), tint = (trail
    /// colour, window height pt). texture(1) is the 16 × 16 letter atlas.
    fragment float4 matrixFragment(VertexOut in [[stage_in]],
                                   texture2d<float> tex [[texture(0)]],
                                   texture2d<float> font [[texture(1)]],
                                   sampler samp [[sampler(0)]],
                                   constant Uniforms &u [[buffer(0)]]) {
        const float EDGE_FADE = 30.0;
        const float FADE_WIDTH = 150.0;
        const float TRAIL_LENGTH = 0.2;
        const float FINAL_FADE_START_TIME = 0.8;
        const float LETTER_TILES = 16.0;
        const float LETTER_FLICKER_SPEED = 2.0;

        float letterSize = max(u.params0.x, 1.0);
        float randomness = u.params0.y;
        float overShoot = u.params0.z;
        bool forOpening = u.params0.w > 0.5;
        float duration = u.params1.w;
        // uSize: BMW's actor, the window stretched by 1 + overshoot.
        float2 size = float2(u.tint.w * u.aspect, u.tint.w * (1.0 + overShoot));
        float2 texCoord = in.uv;                 // iTexCoord
        float2 coords = windowUV(in.uv, u);      // = iTexCoord.y * (1 + o) - o / 2

        // getText(coords)
        float2 pixelCoords = coords * size;
        float2 cell = (pixelCoords - letterSize * floor(pixelCoords / letterSize)) / letterSize;
        float2 block = pixelCoords / letterSize - cell;
        cell += floor(bmwHash22(floor(bmwHash22(block) * float2(12.9898, 78.233) +
                                      LETTER_FLICKER_SPEED * u.progress * duration + 42.254)) *
                      LETTER_TILES);
        float textMask = font.sample(samp, cell / LETTER_TILES).r;

        // getRain(coords)
        // column -= mod(column, uLetterSize)
        float column = letterSize * floor(texCoord.x * size.x / letterSize);
        float delay = fract(sin(column) * 78.233) * mix(0.0, 1.0, randomness);
        float speed = fract(cos(column) * 12.989) * mix(0.0, 0.3, randomness) + 1.5;
        float distToDrop = (u.progress * 2.0 - delay) * speed - texCoord.y;
        float rainAlpha = distToDrop >= 0.0 ? exp(-distToDrop / TRAIL_LENGTH) : 0.0;
        float windowAlpha = 1.0 - clamp(size.y * distToDrop, 0.0, FADE_WIDTH) / FADE_WIDTH;
        rainAlpha *= bmwEdgeMask(texCoord * size, size, EDGE_FADE);
        float shorten = max(fract(sin(column + 42.0) * 33.423) * mix(0.0, overShoot * 0.25, randomness), 1e-4);
        rainAlpha *= smoothstep(0.0, 1.0, clamp(texCoord.y / shorten, 0.0, 1.0));
        rainAlpha *= smoothstep(0.0, 1.0, clamp((1.0 - texCoord.y) / shorten, 0.0, 1.0));
        if (forOpening) {
            windowAlpha = 1.0 - windowAlpha;
        }

        // The window (straight alpha), faded behind the drops.
        float4 color = insideWindow(coords) ? tex.sample(samp, coords) : float4(0.0);
        color.a *= windowAlpha;

        float finalFade = 1.0 - clamp((u.progress - FINAL_FADE_START_TIME) / (1.0 - FINAL_FADE_START_TIME), 0.0, 1.0);
        rainAlpha *= finalFade;
        float3 textRGB = mix(u.tint.rgb, u.params1.rgb, min(1.0, pow(rainAlpha + 0.1, 4.0)));
        float textA = rainAlpha * textMask;

        // alphaOver(window, text), straight alpha in, premultiplied out.
        float alpha = mix(color.a, 1.0, textA);
        float3 rgb = mix(color.rgb * color.a, textRGB, textA);
        return float4(rgb, alpha);
    }

    // MARK: - Incinerate (Burn-My-Windows)

    // simplex2D / simplex2DFractal / tritone / alphaOver from
    // Burn-My-Windows' common.glsl (straight alpha).
    static inline float bmwSimplex2D(float2 p) {
        const float K1 = 0.366025404; // (sqrt(3)-1)/2
        const float K2 = 0.211324865; // (3-sqrt(3))/6
        float2 i = floor(p + (p.x + p.y) * K1);
        float2 a = p - i + (i.x + i.y) * K2;
        float m = step(a.y, a.x);
        float2 o = float2(m, 1.0 - m);
        float2 b = a - o + K2;
        float2 c = a - 1.0 + 2.0 * K2;
        float3 h = max(0.5 - float3(dot(a, a), dot(b, b), dot(c, c)), 0.0);
        float3 n = h * h * h * h *
            float3(dot(a, -1.0 + 2.0 * bmwHash22(i + 0.0)), dot(b, -1.0 + 2.0 * bmwHash22(i + o)),
                   dot(c, -1.0 + 2.0 * bmwHash22(i + 1.0)));
        return 0.5 + 0.5 * dot(n, float3(70.0));
    }

    static inline float bmwSimplex2DFractal(float2 p) {
        float2x2 m = float2x2(1.6, 1.2, -1.2, 1.6);
        float f = 0.5000 * bmwSimplex2D(p);
        p = m * p;
        f += 0.2500 * bmwSimplex2D(p);
        p = m * p;
        f += 0.1250 * bmwSimplex2D(p);
        p = m * p;
        f += 0.0625 * bmwSimplex2D(p);
        return f;
    }

    static inline float3 bmwTritone(float val, float3 shadows, float3 midtones, float3 highlights) {
        if (val < 0.5) {
            return mix(shadows, midtones, smoothstep(0.0, 1.0, val * 2.0));
        }
        return mix(midtones, highlights, smoothstep(0.0, 1.0, val * 2.0 - 1.0));
    }

    static inline float4 bmwAlphaOver(float4 under, float4 over) {
        if (under.a == 0.0 && over.a == 0.0) {
            return float4(0.0);
        }
        float alpha = mix(under.a, 1.0, over.a);
        return float4(mix(under.rgb * under.a, over.rgb, over.a) / alpha, alpha);
    }

    /// A port of Burn-My-Windows' "Incinerate" (resources/shaders/
    /// incinerate.frag), line for line: a burning edge spreads from the start
    /// point along a radial gradient mixed with noise, with scorch ahead of
    /// it, trailing flames and smoke with embers behind it. Works in BMW's
    /// straight alpha and converts to premultiplied at the end.
    ///
    /// Adjustments: params0 = (scale, turbulence, opening 0/1, duration s),
    /// params1 = (seed.x, seed.y, window width pt, window height pt),
    /// tint = colour; u.startPos is the start point (window UV).
    fragment float4 incinerateFragment(VertexOut in [[stage_in]],
                                        texture2d<float> tex [[texture(0)]],
                                        sampler samp [[sampler(0)]],
                                        constant Uniforms &u [[buffer(0)]]) {
        float2 texCoord = windowUV(in.uv, u); // iTexCoord
        float uScale = max(u.params0.x, 0.01);
        float uTurbulence = u.params0.y;
        bool uForOpening = u.params0.z > 0.5;
        float uDuration = u.params0.w;
        float2 uSeed = u.params1.xy;
        float2 uSize = max(u.params1.zw, float2(1.0));
        float3 uColor = u.tint.rgb;
        float uProgress = u.progress;

        float SCORCH_WIDTH = 0.2 * uScale;
        float BURN_WIDTH = 0.03 * uScale;
        float SMOKE_WIDTH = 0.9 * uScale;
        float FLAME_WIDTH = 0.2 * uScale;

        float hideThreshold = mix(uForOpening ? 0.0 : -SCORCH_WIDTH, 1.0 + SMOKE_WIDTH, uProgress);

        float2 scorchRange = uForOpening ? float2(hideThreshold - SCORCH_WIDTH, hideThreshold)
                                         : float2(hideThreshold, hideThreshold + SCORCH_WIDTH);
        float2 burnRange = float2(hideThreshold - BURN_WIDTH, hideThreshold + BURN_WIDTH);
        float2 flameRange = float2(hideThreshold - FLAME_WIDTH, hideThreshold);
        float2 smokeRange = float2(hideThreshold - SMOKE_WIDTH, hideThreshold);

        float circle = length((texCoord - u.startPos) * (uSize / max(uSize.x, uSize.y)));

        float2 uv = texCoord / uScale * uSize / 1.5;
        float smokeNoise = bmwSimplex2DFractal(uv * 0.01 + uSeed + uProgress * float2(0.0, 0.3 * uDuration));

        float gradient = mix(circle, smokeNoise, 200.0 * uTurbulence * uScale / max(uSize.x, uSize.y));

        float smokeMask = smoothstep(0.0, 1.0, (gradient - smokeRange.x) / SMOKE_WIDTH) *
                          bmwEdgeMask(texCoord * uSize, uSize, 100.0);
        float flameMask = smoothstep(0.0, 1.0, (gradient - flameRange.x) / FLAME_WIDTH) *
                          bmwEdgeMask(texCoord * uSize, uSize, 20.0);
        float fireMask = smoothstep(1.0, 0.0, abs(gradient - hideThreshold) / BURN_WIDTH);
        float scorchMask = smoothstep(1.0, 0.0, (gradient - scorchRange.x) / SCORCH_WIDTH);

        if (uForOpening) {
            scorchMask = 1.0 - scorchMask;
        }

        // Derivatives in uniform control flow, used below for the scorch
        // distortion.
        float2 gradientSlope = float2(dfdx(gradient), dfdy(gradient));

        if (!insideWindow(texCoord)) {
            return float4(0.0);
        }

        float4 oColor = float4(0.0);

        if ((!uForOpening && gradient > hideThreshold) || (uForOpening && gradient < hideThreshold)) {
            float2 distort = float2(0.0);
            if (scorchRange.x < gradient && gradient < scorchRange.y) {
                distort = gradientSlope * scorchMask * 5.0;
            }
            oColor = tex.sample(samp, texCoord + distort);
        }

        // Smoke and embers.
        if (smokeRange.x < gradient && gradient < smokeRange.y) {
            float smoke = smokeMask * smokeNoise;
            oColor = bmwAlphaOver(oColor, float4(0.5 * float3(smoke), smoke));

            float emberNoise = bmwSimplex2DFractal(uv * 0.05 + uSeed -
                                                   smokeNoise * float2(0.0, 0.3 * smokeMask * uDuration));
            float embers = clamp(pow(emberNoise + 0.3, 100.0), 0.0, 2.0) * smoke;
            oColor += float4(bmwTritone(embers, float3(0.0), uColor, float3(1.0)), embers);
        }

        // Scorch.
        if (scorchRange.x < gradient && gradient < scorchRange.y) {
            oColor.rgb = mix(oColor.rgb, mix(oColor.rgb, float3(0.1, 0.05, 0.02), 0.4), scorchMask);
        }

        // Trailing flames and the burning edge.
        if (min(burnRange.x, flameRange.x) < gradient && gradient < max(burnRange.y, flameRange.y)) {
            float flameNoise = bmwSimplex2DFractal(uv * 0.02 + uSeed + smokeNoise * float2(0.0, 1.0 * uDuration) +
                                                   float2(0.0, uProgress * uDuration));

            if (flameRange.x < gradient && gradient < flameRange.y) {
                float flame = clamp(pow(flameNoise + 0.3, 20.0), 0.0, 2.0) * flameMask;
                flame += clamp(pow(flameNoise + 0.4, 10.0), 0.0, 2.0) * flameMask * flameMask * 0.1;
                oColor += float4(bmwTritone(flame, float3(0.0), uColor, float3(1.0)), flame);
            }

            if (burnRange.x < gradient && gradient < burnRange.y) {
                float fire = fireMask * pow(flameNoise + 0.4, 4.0) * oColor.a;
                oColor += float4(bmwTritone(fire, float3(0.0), uColor, float3(1.0)), fire);
            }
        }

        // GNOME writes BMW's straight-alpha result clamped to 0...1;
        // premultiply that for the compositor here.
        float alpha = clamp(oColor.a, 0.0, 1.0);
        return float4(clamp(oColor.rgb, 0.0, 1.0) * alpha, alpha);
    }

    /// Compiz's "Dream", as an open: the window fades in through soft wavy
    /// ripples that calm down as it becomes solid.
    ///
    /// Adjustments: params0 = (wave strength, -, -, -).
    fragment float4 dreamFragment(VertexOut in [[stage_in]],
                                   texture2d<float> tex [[texture(0)]],
                                   sampler samp [[sampler(0)]],
                                   constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        float calm = (1.0 - u.progress) * (1.0 - u.progress);
        float phase = u.progress * 10.0 + u.seed;
        float2 ripple = float2(sin(wUV.y * 22.0 + phase) * 0.035,
                               sin(wUV.x * 16.0 + phase * 0.8) * 0.015) * calm * u.params0.x;
        float2 sampleUV = wUV + ripple;
        if (!insideWindow(sampleUV)) {
            return float4(0.0);
        }
        float4 src = tex.sample(samp, sampleUV);
        float3 rgb = mix(src.rgb, float3(1.0), calm * 0.25);
        float alpha = src.a * smoothstep(0.0, 0.85, u.progress);
        return float4(rgb * alpha, alpha);
    }

    // MARK: - Glide transform (maximize/minimize)

    /// The "Glide" adjust effect: the window's rect is eased from start to
    /// end by the Swift side with no overshoot, and the content simply
    /// scales along with it — no ripple.
    fragment float4 glideFragment(VertexOut in [[stage_in]],
                                   texture2d<float> tex [[texture(0)]],
                                   sampler samp [[sampler(0)]],
                                   constant Uniforms &u [[buffer(0)]]) {
        float2 wUV = windowUV(in.uv, u);
        if (!insideWindow(wUV)) {
            return float4(0.0);
        }
        float4 src = tex.sample(samp, wUV);
        return float4(src.rgb * src.a, src.a);
    }

    // MARK: - Wobbly drag (spring mesh, see WobblyDrag.swift)

    /// Each vertex is (clip-space x, y, then uv) — the mesh's shape comes
    /// entirely from the CPU-side spring simulation.
    vertex VertexOut meshVertex(uint vertexID [[vertex_id]],
                                const device float4 *vertices [[buffer(0)]]) {
        float4 v = vertices[vertexID];
        VertexOut out;
        out.position = float4(v.xy, 0.0, 1.0);
        out.uv = v.zw;
        return out;
    }

    fragment float4 meshFragment(VertexOut in [[stage_in]],
                                  texture2d<float> tex [[texture(0)]],
                                  sampler samp [[sampler(0)]]) {
        float4 src = tex.sample(samp, in.uv);
        return float4(src.rgb * src.a, src.a);
    }

    struct ShadowParams {
        float2 size;    // window size, points
        float radius;   // window corner radius, points
        float margin;   // how far the shadow reaches past the edges, points
        float opacity;
    };

    /// Soft drop shadow under the wobbling window, standing in for the real
    /// window's own shadow while that window is hidden. `in.uv` is in points
    /// from the window's top-left and runs `margin` past each edge.
    fragment float4 meshShadowFragment(VertexOut in [[stage_in]],
                                        constant ShadowParams &s [[buffer(0)]]) {
        float2 halfSize = s.size * 0.5;
        float2 d = abs(in.uv - halfSize) - (halfSize - s.radius);
        float dist = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - s.radius;
        float alpha = s.opacity * (1.0 - smoothstep(-s.margin * 0.25, s.margin, dist));
        return float4(0.0, 0.0, 0.0, alpha);
    }

    // MARK: - Mesh open/close effects (see MeshAnimations.swift)

    struct EffectMeshVertexIn {
        float4 position;    // clip space (projected on the CPU, w kept for
                            // perspective-correct texturing)
        float4 attributes;  // u, v, shade, alpha
        float4 extra;       // saturation, unused, unused, unused
    };

    struct EffectMeshVaryings {
        float4 position [[position]];
        float2 uv;
        float shade;
        float alpha;
        float saturation;
    };

    vertex EffectMeshVaryings effectMeshVertex(uint vertexID [[vertex_id]],
                                               const device EffectMeshVertexIn *vertices [[buffer(0)]]) {
        EffectMeshVertexIn v = vertices[vertexID];
        EffectMeshVaryings out;
        out.position = v.position;
        out.uv = v.attributes.xy;
        out.shade = v.attributes.z;
        out.alpha = v.attributes.w;
        out.saturation = v.extra.x;
        return out;
    }

    fragment float4 effectMeshFragment(EffectMeshVaryings in [[stage_in]],
                                        texture2d<float> tex [[texture(0)]],
                                        sampler samp [[sampler(0)]]) {
        float4 src = tex.sample(samp, in.uv);
        float alpha = src.a * in.alpha;
        float luma = dot(src.rgb, float3(0.299, 0.587, 0.114));
        float3 rgb = mix(float3(luma), src.rgb, saturate(in.saturation));
        return float4(rgb * in.shade * alpha, alpha);
    }

    // ---- Particle effects (Burn (Compiz)) ----
    // Quads built on the CPU each frame: clip-space position, the quad's own
    // 0...1 uv, and a colour. The window is drawn with particleWindowFragment;
    // every particle pass (darken, smoke, fire) uses particleSpriteFragment
    // and differs only in its pipeline's blend state.

    struct ParticleVertexIn {
        float2 position;
        float2 uv;
        float4 color;
    };

    struct ParticleVaryings {
        float4 position [[position]];
        float2 uv;
        float4 color;
    };

    vertex ParticleVaryings particleVertex(uint vertexID [[vertex_id]],
                                           const device ParticleVertexIn *vertices [[buffer(0)]]) {
        ParticleVertexIn v = vertices[vertexID];
        ParticleVaryings out;
        out.position = float4(v.position, 0.0, 1.0);
        out.uv = v.uv;
        out.color = v.color;
        return out;
    }

    fragment float4 particleWindowFragment(ParticleVaryings in [[stage_in]],
                                           texture2d<float> tex [[texture(0)]],
                                           sampler samp [[sampler(0)]]) {
        float4 src = tex.sample(samp, in.uv);
        return float4(src.rgb * src.a, src.a);
    }

    // Bonanza's window: drawn outside a circle (centre in.color.xy in uv,
    // radius in.color.z in window widths, in.color.w = height / width).
    fragment float4 particleWindowHoleFragment(ParticleVaryings in [[stage_in]],
                                               texture2d<float> tex [[texture(0)]],
                                               sampler samp [[sampler(0)]]) {
        float2 d = (in.uv - in.color.xy) * float2(1.0, in.color.w);
        if (length(d) < in.color.z) {
            discard_fragment();
        }
        float4 src = tex.sample(samp, in.uv);
        return float4(src.rgb * src.a, src.a);
    }

    // Stands in for Compiz's 32x32 `fireTex`: a white sprite whose alpha
    // falls off softly from the centre, tinted by the vertex colour.
    fragment float4 particleSpriteFragment(ParticleVaryings in [[stage_in]]) {
        float falloff = saturate(1.0 - length(in.uv * 2.0 - 1.0));
        return float4(in.color.rgb, in.color.a * falloff * falloff);
    }
    """
}
