import Foundation
import Metal

enum MetalContext {
    static let device: MTLDevice? = MTLCreateSystemDefaultDevice()

    static let library: MTLLibrary? = {
        guard let device else { return nil }
        do {
            return try device.makeLibrary(source: ShaderSource.metalSource, options: nil)
        } catch {
            NSLog("Compiz Rejuvenated: failed to compile shaders: \(error)")
            return nil
        }
    }()
}
