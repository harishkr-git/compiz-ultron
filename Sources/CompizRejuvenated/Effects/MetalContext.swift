import Foundation
import Metal

enum MetalContext {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()

    static let library: MTLLibrary? = {
        guard let device else { return nil }
        do {
            // The Burn-My-Windows ports use ShaderSource's VertexOut and Uniforms.
            return try device.makeLibrary(source: ShaderSource.metalSource + "\n" + BMWShaderSource.metalSource,
                                          options: nil)
        } catch {
            NSLog("Compiz Rejuvenated: failed to compile shaders: \(error)")
            return nil
        }
    }()
}
