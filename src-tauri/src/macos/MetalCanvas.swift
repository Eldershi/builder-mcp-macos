import MetalKit
import Foundation

@MainActor final class MetalCanvas: MTKView {
    private let renderer: MetalRenderer
    private let world: StudioWorld
    var options: MetalOptions
    var whiteCanvas = false {
        didSet { if whiteCanvas != oldValue { invalidateFrame() } }
    }
    var canvasRGB: SIMD3<Float>? {
        didSet { if canvasRGB != oldValue { invalidateFrame() } }
    }
    var onFailure: ((Error) -> Void)?
    var onPresented: (() -> Void)?
    var onHistogram: ((LightHistogram) -> Void)? {
        didSet {
            cancelHistogram()
            scheduleHistogram()
        }
    }
    private var histogramGeneration = 0
    private var histogramPending = false
    private var lastSampleTime: CFTimeInterval = 0
    private var geometry = MetalSceneBuffers()
    private var floorBuffers = MetalFloorBuffers()
    private var floorRevision = -1
    private var loadedFloor: PreviewFloorPlane?
    private var loadedRevision = -1
    private var lastFrame: MetalFrame?
    private var textureGeneration = -1
    private var preparing = false
    private var showingFirstFrame = true
    private let timed = ProcessInfo.processInfo.environment["BUILDER_METAL_TIMINGS"] == "1"

    init(renderer: MetalRenderer, world: StudioWorld, options: MetalOptions) {
        self.renderer = renderer
        self.world = world
        self.options = options
        super.init(frame: .zero, device: renderer.device)
        colorPixelFormat = .bgra8Unorm
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = false
        framebufferOnly = true
        layer?.isOpaque = false
        setAccessibilityElement(false)
    }
    override var isOpaque: Bool { false }
    required init(coder: NSCoder) { fatalError("MetalCanvas requires a renderer") }

    override func layout() {
        super.layout()
        resizeCanvas()
    }
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resizeCanvas()
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        resizeCanvas()
    }

    private func resizeCanvas() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let size = convertToBacking(bounds).size
        let scale = min(1, sqrt(3_000_000 / max(1, size.width * size.height)))
        let target = CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
        if drawableSize != target {
            drawableSize = target
            invalidateFrame()
        }
    }

    func invalidateFrame() {
        if !isHidden { needsDisplay = true }
    }

    func sampleHistogram(_ completion: @escaping (LightHistogram?) -> Void) {
        guard !isHidden, let frame = lastFrame, options.style.id == frame.style.id
        else { completion(nil); return }
        renderer.sampleHistogram(frame: frame) { [weak self] result in
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isHidden, self.options.style.id == frame.style.id
                else { completion(nil); return }
                completion(result)
            }
        }
    }

    private func cancelHistogram() {
        histogramGeneration &+= 1
        histogramPending = false
    }

    // Coalesce slider and camera drags, including the last frame after a drag.
    private func scheduleHistogram() {
        guard onHistogram != nil, !isHidden, !histogramPending, lastFrame != nil else { return }
        histogramPending = true
        let generation = histogramGeneration
        let delay = max(0, lastSampleTime + 0.1 - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.histogramGeneration == generation else { return }
            self.histogramPending = false
            self.lastSampleTime = CACurrentMediaTime()
            self.sampleHistogram { [weak self] result in
                guard let self, self.histogramGeneration == generation, let result else { return }
                self.onHistogram?(result)
            }
        }
    }

    private func updateGeometry() {
        guard !preparing else { return }
        preparing = true
        let revision = world.geometryRevision
        let chunks = world.metalChunks
        let translucent = world.translucentTextures
        let cache = geometry.geometry
        let device = renderer.device
        let work = Task.detached(priority: .userInitiated) {
            try MetalSceneBuffers.prepare(device: device, chunks: chunks, cached: cache, translucent: translucent)
        }
        Task { [weak self] in
            do {
                let buffers = try await work.value
                guard let self else { return }
                self.preparing = false
                if revision == self.world.geometryRevision {
                    self.lastFrame = nil
                    self.geometry = buffers
                    self.loadedRevision = revision
                }
                self.invalidateFrame()
            } catch {
                self?.preparing = false
                self?.onFailure?(error)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden, window != nil, drawableSize.width > 0, drawableSize.height > 0 else { return }
        if loadedRevision != world.geometryRevision {
            updateGeometry()
            return
        }
        do {
            if world.floorRevision != floorRevision || world.floorPlane != loadedFloor {
                try floorBuffers.update(device: renderer.device, meshes: world.floorInstances, plane: world.floorPlane)
                renderer.pruneFloorTextures(in: world.metalTextures)
                floorRevision = world.floorRevision
                loadedFloor = world.floorPlane
                lastFrame = nil
            }
            let reset = textureGeneration != world.textureGeneration
            let updates = reset ? world.metalTextures : world.changedTextures.reduce(into: [String: Data]()) {
                $0[$1] = world.metalTextures[$1]
            }
            try renderer.updateTextures(updates, reset: reset)
            textureGeneration = world.textureGeneration
            world.changedTextures.removeAll(keepingCapacity: true)
            guard let drawable = currentDrawable else { return }
            let frame = world.frame(width: drawable.texture.width, height: drawable.texture.height,
                                    options: options, tilt: renderer.profile.sunPathRotation)
            // Hover, selection and grid changes only need to composite the guides.
            let redraw = frame.requiresLightingUpdate(from: lastFrame) || reset || !updates.isEmpty
            let cmd = try renderer.render(frame: frame, batches: geometry.batches, lines: world.guides,
                                          drawable: drawable, white: whiteCanvas, redraw: redraw, background: canvasRGB,
                                          floor: floorBuffers.batches)
            let measure = timed
            let count = geometry.batches.count + floorBuffers.batches.count
            cmd.addCompletedHandler { [weak self] command in
                if let error = command.error {
                    DispatchQueue.main.async { self?.onFailure?(error) }
                } else if measure {
                    let ms = (command.gpuEndTime - command.gpuStartTime) * 1000
                    NSLog("Builder Metal %.0fx%.0f style=%d batches=%d shadows=%d redraw=%d gpuMs=%.3f",
                          frame.width, frame.height, frame.style.id, count, frame.shadows ? 1 : 0, redraw ? 1 : 0, ms)
                }
            }
            cmd.commit()
            let sample = onHistogram != nil && (showingFirstFrame || redraw || lastFrame != frame)
            lastFrame = frame
            if sample { scheduleHistogram() }
            if showingFirstFrame {
                showingFirstFrame = false
                onPresented?()
            }
        } catch { onFailure?(error) }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                showingFirstFrame = true
                cancelHistogram()
            }
        }
    }
}
