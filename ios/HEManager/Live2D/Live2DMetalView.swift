import MetalKit
import SwiftUI
import UIKit

struct Live2DMetalView: UIViewRepresentable {
    let renderer: HELive2DRenderer
    let interaction: Live2DInteraction
    let active: Bool
    let showTiming: Bool
    let cameraRevision: Int
    let onPresented: () -> Void
    let onTiming: (String) -> Void

    func makeUIView(context: Context) -> Live2DStage {
        let view = Live2DStage(renderer: renderer, interaction: interaction)
        view.onPresented = onPresented
        view.onTiming = onTiming
        return view
    }

    func updateUIView(_ view: Live2DStage, context: Context) {
        view.isPaused = !active
        view.showTiming = showTiming
        view.setCameraRevision(cameraRevision)
        if !active { view.suspend() }
    }

    static func dismantleUIView(_ view: Live2DStage, coordinator: ()) {
        view.isPaused = true
        view.delegate = nil
        view.suspend()
    }
}

final class Live2DStage: MTKView, MTKViewDelegate {
    private let renderer: HELive2DRenderer
    private let interaction: Live2DInteraction
    private var lastDraw: CFTimeInterval?
    private var firstFrame = true
    private var started = false
    private var presentedTimes: [CFTimeInterval] = []
    private var pendingTouch: CFTimeInterval?
    private var touchLatency: CFTimeInterval?

    private var primary: UITouch?
    private var origin = CGPoint.zero
    private var maxTravel: CGFloat = 0
    private var cameraGesture: CameraGesture?
    private var suppressCharacterTouch = false
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var cameraRevision = 0

    var onPresented: (() -> Void)?
    var onTiming: ((String) -> Void)?
    var showTiming = false {
        didSet {
            if oldValue != showTiming {
                presentedTimes.removeAll(keepingCapacity: true)
                pendingTouch = nil
                touchLatency = nil
            }
        }
    }

    init(renderer: HELive2DRenderer, interaction: Live2DInteraction) {
        self.renderer = renderer
        self.interaction = interaction
        super.init(frame: .zero, device: MTLCreateSystemDefaultDevice())
        isMultipleTouchEnabled = true
        preferredFramesPerSecond = 60
        autoResizeDrawable = false
        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        framebufferOnly = true
        isOpaque = true
        clearColor = MTLClearColorMake(0.035, 0.045, 0.07, 1)
        accessibilityIdentifier = "live2d-metal-stage"
        isAccessibilityElement = true
        accessibilityLabel = "Live2D 角色舞台"
        accessibilityTraits = .allowsDirectInteraction
        delegate = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("Use init(renderer:interaction:)") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = min(2, window?.screen.scale ?? traitCollection.displayScale)
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if size.width > 0, size.height > 0, size != drawableSize { drawableSize = size }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard window != nil else { return }
        let now = CACurrentMediaTime()
        let delta = min(0.05, lastDraw.map { now - $0 } ?? 1.0 / 60)
        if !started {
            started = true
            interaction.call("start")
        }
        let shouldReport = firstFrame || showTiming
        let inputTime = pendingTouch
        let didDraw = renderer.draw(in: view, delta: delta, beforeMotion: {
            self.interaction.call("tick", [delta])
            self.interaction.call("beforeMotion")
        }, afterMotion: {
            self.interaction.call("afterMotion")
        }, presented: { [weak self] time in
            if shouldReport {
                DispatchQueue.main.async { self?.presented(time, inputTime: inputTime) }
            }
        })
        if didDraw {
            lastDraw = now
            pendingTouch = nil
        }
    }

    private func presented(_ time: CFTimeInterval, inputTime: CFTimeInterval?) {
        guard time > 0 else { return }
        if firstFrame {
            firstFrame = false
            onPresented?()
        }
        guard showTiming else { return }
        if let inputTime { touchLatency = max(0, time - inputTime) }
        presentedTimes.append(time)
        guard let first = presentedTimes.first, time - first >= 1 else { return }
        let fps = Double(presentedTimes.count - 1) / (time - first)
        let gaps = zip(presentedTimes, presentedTimes.dropFirst()).map { $1 - $0 }.sorted()
        let p95 = gaps[Int(Double(gaps.count - 1) * 0.95)] * 1_000
        #if targetEnvironment(simulator)
        let inputLabel = "触控到渲染"
        #else
        let inputLabel = "触控到呈现"
        #endif
        let touch = touchLatency.map { String(format: " · %@ %.0f ms", inputLabel, $0 * 1_000) } ?? ""
        onTiming?(String(format: "%.0f FPS · P95 %.1f ms", fps, p95) + touch)
        presentedTimes = [time]
    }

    func suspend() {
        cancelCharacterTouch()
        cameraGesture = nil
        suppressCharacterTouch = false
        lastDraw = nil
        presentedTimes.removeAll(keepingCapacity: true)
        pendingTouch = nil
    }

    func setCameraRevision(_ value: Int) {
        guard value != cameraRevision else { return }
        cameraRevision = value
        zoom = 1
        offset = .zero
        renderer.setCamera(zoom: zoom, offset: offset)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !firstFrame else { return }
        let active = activeTouches(event)
        if active.count >= 2 {
            cancelCharacterTouch()
            suppressCharacterTouch = true
            if cameraGesture == nil { startCamera(active) }
            return
        }
        guard !suppressCharacterTouch, primary == nil, let touch = touches.first else { return }
        primary = touch
        origin = touch.location(in: self)
        maxTravel = 0
        let point = controllerPoint(origin)
        interaction.call("down", [renderer.hitAreas(at: origin, in: bounds.size), point.x, point.y])
        if showTiming { pendingTouch = touch.timestamp }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let cameraGesture {
            moveCamera(cameraGesture)
            return
        }
        guard let touch = primary, touches.contains(touch) else { return }
        let location = touch.location(in: self)
        maxTravel = max(maxTravel, hypot(location.x - origin.x, location.y - origin.y))
        let point = controllerPoint(location)
        let suppressGaze = interaction.call("move", [point.x, point.y])?.toBool() ?? false
        if maxTravel > 3 && !suppressGaze {
            renderer.setGaze(at: location, in: bounds.size)
        } else if suppressGaze {
            renderer.resetGaze()
        }
        if showTiming { pendingTouch = touch.timestamp }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = primary, touches.contains(touch) {
            let location = touch.location(in: self)
            let point = controllerPoint(location)
            let distance = max(maxTravel, hypot(location.x - origin.x, location.y - origin.y))
            primary = nil
            renderer.resetGaze()
            interaction.call("up", [renderer.hitAreas(at: location, in: bounds.size), point.x, point.y, distance >= 10])
            if showTiming { pendingTouch = touch.timestamp }
        }
        finishCamera(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let touch = primary, touches.contains(touch) { cancelCharacterTouch() }
        finishCamera(event)
    }

    private func cancelCharacterTouch() {
        if primary != nil {
            primary = nil
            interaction.call("cancel")
        }
        renderer.resetGaze()
    }

    private func controllerPoint(_ point: CGPoint) -> CGPoint {
        let scale = renderer.controllerScale(in: bounds.size)
        return CGPoint(x: point.x * scale, y: point.y * scale)
    }

    private func activeTouches(_ event: UIEvent?) -> [UITouch] {
        (event?.touches(for: self) ?? []).filter { $0.phase != .ended && $0.phase != .cancelled }
    }

    private func startCamera(_ touches: [UITouch]) {
        let first = touches[0]
        let second = touches[1]
        let a = first.location(in: self)
        let b = second.location(in: self)
        cameraGesture = CameraGesture(first: first, second: second, center: midpoint(a, b),
                                      distance: max(1, hypot(a.x - b.x, a.y - b.y)), zoom: zoom, offset: offset)
    }

    private func moveCamera(_ gesture: CameraGesture) {
        let a = gesture.first.location(in: self)
        let b = gesture.second.location(in: self)
        let center = midpoint(a, b)
        zoom = min(4, max(0.6, gesture.zoom * hypot(a.x - b.x, a.y - b.y) / gesture.distance))
        let factor = zoom / gesture.zoom
        let anchor = CGPoint(x: gesture.center.x - bounds.midX, y: gesture.center.y - bounds.midY)
        offset = CGPoint(x: center.x - bounds.midX - (anchor.x - gesture.offset.x) * factor,
                         y: center.y - bounds.midY - (anchor.y - gesture.offset.y) * factor)
        renderer.setCamera(zoom: zoom, offset: offset)
    }

    private func finishCamera(_ event: UIEvent?) {
        let remaining = activeTouches(event)
        if let gesture = cameraGesture, !remaining.contains(gesture.first) || !remaining.contains(gesture.second) {
            cameraGesture = nil
            if remaining.count >= 2 { startCamera(remaining) }
        }
        if remaining.isEmpty { suppressCharacterTouch = false }
    }

    private func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
    }

    private struct CameraGesture {
        let first: UITouch
        let second: UITouch
        let center: CGPoint
        let distance: CGFloat
        let zoom: CGFloat
        let offset: CGPoint
    }
}
