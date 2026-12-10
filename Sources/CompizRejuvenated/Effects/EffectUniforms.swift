import simd

/// Mirrors the `Uniforms` struct declared in ShaderSource.swift. Metal lays
/// out constant-buffer structs using plain C alignment rules (not std140);
/// with this field order (Float, Float, three SIMD2<Float>, Float, then
/// three SIMD4<Float>) Swift's natural layout already lands on the same
/// 96-byte, 16-byte-aligned offsets Metal expects (the first SIMD4 starts
/// at 48), so no manual padding fields are needed.
///
/// `windowOrigin`/`windowSize` describe, in this uniform's own normalized
/// 0...1 canvas-UV space, the sub-rectangle that corresponds to the actual
/// captured window — the overlay's canvas is intentionally bigger than the
/// window itself (see OverlayWindow's padding) so effects like flames or
/// flying glass shards have room to extend past the window's own edges.
struct EffectUniforms {
    var progress: Float
    var seed: Float
    var windowOrigin: SIMD2<Float>
    var windowSize: SIMD2<Float>
    /// Where the effect ignites, in window UV (0,0 = window's top-left).
    var startPos: SIMD2<Float>
    /// Window width / height in points, so effects can measure round distances.
    var aspect: Float
    /// The effect's adjustments (see `ShaderTuning`).
    var params0: SIMD4<Float>
    var params1: SIMD4<Float>
    var tint: SIMD4<Float>
}
