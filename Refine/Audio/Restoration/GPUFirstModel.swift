/// Computes each block on the GPU while the app may use it, and on the processor the rest of the time. A block the GPU
/// fails on is computed again on the processor, so losing the GPU half-way never ends a restoration.
final class GPUFirstModel: SpectralModel {
    let frameCount: Int
    private let access: ComputeAccess
    private let loadGPU: () throws -> any SpectralModel
    private let loadProcessor: () throws -> any SpectralModel
    /// Each is loaded when it is first needed: most restorations never leave the GPU.
    private var gpu: (any SpectralModel)?
    private var processor: (any SpectralModel)?

    /// - Parameters:
    ///   - gpu: loads the model for the GPU.
    ///   - processor: loads the same one for the processor.
    init(
        access: ComputeAccess, gpu loadGPU: @escaping () throws -> any SpectralModel,
        processor loadProcessor: @escaping () throws -> any SpectralModel
    ) throws {
        self.access = access
        self.loadGPU = loadGPU
        self.loadProcessor = loadProcessor
        gpu = access.allowsGPU ? try? loadGPU() : nil
        processor = gpu == nil ? try loadProcessor() : nil
        frameCount = (gpu ?? processor)!.frameCount
    }

    func transform(real: inout [Float], imag: inout [Float]) throws {
        try access.checkpoint()
        let block = (real, imag)
        if gpu == nil, access.allowsGPU { gpu = try? loadGPU() }
        if let gpu, let computed = try? access.withGPU({
            var (real, imag) = block
            try gpu.transform(real: &real, imag: &imag)
            return (real, imag)
        }) {
            (real, imag) = computed
            return
        }
        let model = try processor ?? loadProcessor()
        processor = model
        try model.transform(real: &real, imag: &imag)
    }
}
