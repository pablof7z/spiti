import SwiftUI
import SpitiCore
import SpitiDesignSystem
import UIKit

// MARK: - Full-Window Interactive Lightbox

public struct MermaidLightboxView: View {
    public let layout: MermaidFlowchartLayout
    public let spec: MermaidFlowchartSpec
    public let allowsEditing: Bool
    public let onRequestEdit: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var viewportSize: CGSize = .zero
    @State private var camera: MermaidViewportCamera = .identity
    @State private var hasUserInteracted = false
    @State private var focusedNodeID: String? = nil
    @State private var inertiaCancelToken: Int = 0

    private let fitPadding: CGFloat = 48

    private var viewportCenter: CGPoint {
        CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Color(.systemBackground)
                .ignoresSafeArea()

            MermaidFlowchartCanvasView(
                layout: layout,
                camera: camera,
                focusedNodeID: focusedNodeID
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .overlay {
                MermaidViewportGestureOverlay(
                    cancelToken: inertiaCancelToken,
                    onPan: { delta in
                        hasUserInteracted = true
                        camera = camera.panning(by: delta)
                    },
                    onZoom: { factor, anchor in
                        hasUserInteracted = true
                        camera = camera.zooming(to: camera.scale * factor, anchoredAt: anchor)
                    },
                    onSingleTap: { point in
                        let hit = layout.nodeID(at: camera.worldPoint(for: point))
                        let nextFocus = (hit == focusedNodeID) ? nil : hit
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            focusedNodeID = nextFocus
                        }
                    },
                    onDoubleTap: { point in
                        let target = camera.smartZoomToggle(
                            at: point,
                            contentSize: layout.size,
                            viewportSize: viewportSize,
                            padding: fitPadding
                        )
                        animateCamera(to: target)
                    }
                )
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                guard newSize.width > 0, newSize.height > 0 else { return }
                viewportSize = newSize
                if !hasUserInteracted {
                    camera = MermaidViewportCamera.fit(
                        contentSize: layout.size,
                        viewportSize: newSize,
                        padding: fitPadding
                    )
                }
            }
            .ignoresSafeArea()

            floatingControlsBar
        }
        .accessibilityAction(.escape) {
            dismiss()
        }
        .accessibilityIdentifier("mermaid-lightbox")
    }

    private var floatingControlsBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    animateCamera(to: camera.zooming(to: camera.scale / 1.25, anchoredAt: viewportCenter))
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                        .frame(width: 36, height: 36)
                }
                .keyboardShortcut("-", modifiers: .command)
                .accessibilityLabel("Zoom Out")

                Button {
                    animateCamera(
                        to: MermaidViewportCamera.fit(
                            contentSize: layout.size,
                            viewportSize: viewportSize,
                            padding: fitPadding
                        )
                    )
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .frame(width: 36, height: 36)
                }
                .keyboardShortcut("0", modifiers: .command)
                .accessibilityLabel("Fit Diagram")

                Button {
                    animateCamera(to: centeredAtOneHundredPercent())
                } label: {
                    Image(systemName: "1.magnifyingglass")
                        .frame(width: 36, height: 36)
                }
                .keyboardShortcut("1", modifiers: .command)
                .accessibilityLabel("Actual Size")

                Button {
                    animateCamera(to: camera.zooming(to: camera.scale * 1.25, anchoredAt: viewportCenter))
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                        .frame(width: 36, height: 36)
                }
                .keyboardShortcut("=", modifiers: .command)
                .accessibilityLabel("Zoom In")

                Text("\(Int(round(camera.scale * 100)))%")
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityLabel("Zoom \(Int(round(camera.scale * 100))) percent")
            }
            .buttonBorderShape(.circle)
            .buttonStyle(.glass)

            Spacer()

            HStack(spacing: 8) {
                if allowsEditing, let onRequestEdit {
                    Button {
                        onRequestEdit()
                    } label: {
                        Image(systemName: "pencil")
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Edit Diagram")
                }

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .frame(width: 36, height: 36)
                }
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close Diagram")
                .accessibilityIdentifier("mermaid-lightbox-close")
            }
            .buttonBorderShape(.circle)
            .buttonStyle(.glass)
        }
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private func centeredAtOneHundredPercent() -> MermaidViewportCamera {
        let tx = (viewportSize.width - layout.size.width) / 2
        let ty = (viewportSize.height - layout.size.height) / 2
        return MermaidViewportCamera(translation: CGPoint(x: tx, y: ty), scale: 1.0)
    }

    private func animateCamera(to target: MermaidViewportCamera) {
        hasUserInteracted = true
        inertiaCancelToken &+= 1
        withAnimation(reduceMotion ? nil : .spring(duration: 0.28, bounce: 0.0)) {
            camera = target
        }
    }

    public init(
        layout: MermaidFlowchartLayout,
        spec: MermaidFlowchartSpec,
        allowsEditing: Bool,
        onRequestEdit: (() -> Void)?
    ) {
        self.layout = layout
        self.spec = spec
        self.allowsEditing = allowsEditing
        self.onRequestEdit = onRequestEdit
    }
}

private struct MermaidViewportGestureOverlay: UIViewRepresentable {
    let cancelToken: Int
    let onPan: (CGSize) -> Void
    let onZoom: (CGFloat, CGPoint) -> Void
    let onSingleTap: (CGPoint) -> Void
    let onDoubleTap: (CGPoint) -> Void

    func makeUIView(context: Context) -> MermaidViewportGestureView {
        let view = MermaidViewportGestureView()
        view.onPan = onPan
        view.onZoom = onZoom
        view.onSingleTap = onSingleTap
        view.onDoubleTap = onDoubleTap
        return view
    }

    func updateUIView(_ uiView: MermaidViewportGestureView, context: Context) {
        uiView.onPan = onPan
        uiView.onZoom = onZoom
        uiView.onSingleTap = onSingleTap
        uiView.onDoubleTap = onDoubleTap
        if uiView.lastCancelToken != cancelToken {
            uiView.lastCancelToken = cancelToken
            uiView.stopInertia()
        }
    }
}

private final class MermaidViewportGestureView: UIView, UIGestureRecognizerDelegate {
    var onPan: ((CGSize) -> Void)?
    var onZoom: ((CGFloat, CGPoint) -> Void)?
    var onSingleTap: ((CGPoint) -> Void)?
    var onDoubleTap: ((CGPoint) -> Void)?
    var lastCancelToken: Int = 0

    private var dragPan: UIPanGestureRecognizer!
    private var scrollPan: UIPanGestureRecognizer!
    private var pinch: UIPinchGestureRecognizer!

    private var displayLink: CADisplayLink?
    private var inertiaVelocity: CGPoint = .zero
    private var lastFrameTimestamp: CFTimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true

        dragPan = UIPanGestureRecognizer(target: self, action: #selector(handleDragPan(_:)))
        dragPan.maximumNumberOfTouches = 1
        dragPan.delegate = self
        addGestureRecognizer(dragPan)

        scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollPan(_:)))
        scrollPan.allowedScrollTypesMask = [.continuous, .discrete]
        scrollPan.allowedTouchTypes = []
        scrollPan.delegate = self
        addGestureRecognizer(scrollPan)

        pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.delegate = self
        addGestureRecognizer(pinch)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.require(toFail: doubleTap)
        addGestureRecognizer(singleTap)
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        stopInertia()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            stopInertia()
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        let isPinchAndScroll =
            (gestureRecognizer === pinch && otherGestureRecognizer === scrollPan)
            || (gestureRecognizer === scrollPan && otherGestureRecognizer === pinch)
        return isPinchAndScroll
    }

    @objc private func handleDragPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            stopInertia()
        case .changed:
            let delta = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            onPan?(CGSize(width: delta.x, height: delta.y))
        case .ended:
            let velocity = gesture.velocity(in: self)
            startInertiaIfNeeded(velocity: velocity)
        case .cancelled, .failed:
            stopInertia()
        default:
            break
        }
    }

    @objc private func handleScrollPan(_ gesture: UIPanGestureRecognizer) {
        switch gesture.state {
        case .began:
            stopInertia()
        case .changed:
            let delta = gesture.translation(in: self)
            gesture.setTranslation(.zero, in: self)
            if gesture.modifierFlags.contains(.command) || gesture.modifierFlags.contains(.control) {
                let anchor = gesture.location(in: self)
                let clampedDeltaY = max(-120, min(120, delta.y))
                let factor = exp(clampedDeltaY * 0.008)
                onZoom?(factor, anchor)
            } else {
                onPan?(CGSize(width: delta.x, height: delta.y))
            }
        default:
            break
        }
    }

    @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            stopInertia()
        case .changed:
            let factor = gesture.scale
            gesture.scale = 1.0
            let anchor = gesture.location(in: self)
            onZoom?(factor, anchor)
        default:
            break
        }
    }

    @objc private func handleSingleTap(_ gesture: UITapGestureRecognizer) {
        stopInertia()
        onSingleTap?(gesture.location(in: self))
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        stopInertia()
        onDoubleTap?(gesture.location(in: self))
    }

    private func startInertiaIfNeeded(velocity: CGPoint) {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let speed = hypot(velocity.x, velocity.y)
        guard speed > 80 else { return }

        let maxSpeed: CGFloat = 2400
        let scale = speed > maxSpeed ? maxSpeed / speed : 1.0
        inertiaVelocity = CGPoint(x: velocity.x * scale, y: velocity.y * scale)
        lastFrameTimestamp = 0

        let link = CADisplayLink(target: self, selector: #selector(stepInertia(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    @objc private func stepInertia(_ link: CADisplayLink) {
        if lastFrameTimestamp == 0 {
            lastFrameTimestamp = link.timestamp
            return
        }
        let dt = min(1.0 / 30.0, max(0, link.timestamp - lastFrameTimestamp))
        lastFrameTimestamp = link.timestamp

        onPan?(CGSize(width: inertiaVelocity.x * dt, height: inertiaVelocity.y * dt))

        let decay = CGFloat(pow(0.004, dt))
        inertiaVelocity.x *= decay
        inertiaVelocity.y *= decay

        if hypot(inertiaVelocity.x, inertiaVelocity.y) < 18 {
            stopInertia()
        }
    }

    func stopInertia() {
        displayLink?.invalidate()
        displayLink = nil
        inertiaVelocity = .zero
        lastFrameTimestamp = 0
    }
}

// MARK: - Live-Preview Source Editor Sheet

public struct MermaidBlockEditorSheet: View {
    public let initialRawCode: String
    public let onSave: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var draftCode: String

    public init(initialRawCode: String, onSave: @escaping (String) -> Void) {
        self.initialRawCode = initialRawCode
        self.onSave = onSave
        _draftCode = State(initialValue: initialRawCode)
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let spec = MermaidFlowchartParser.parse(draftCode) {
                    let layout = MermaidFlowchartLayout.compute(for: spec)
                    ScrollView([.horizontal, .vertical], showsIndicators: true) {
                        MermaidFlowchartCanvasView(layout: layout)
                            .frame(width: layout.size.width, height: layout.size.height)
                            .padding(12)
                    }
                    .frame(maxHeight: 260)
                    .background(Color(.secondarySystemGroupedBackground))
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                        Text("Not a valid Mermaid flowchart — saving will keep this as a code block.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                }

                Divider()

                TextEditor(text: $draftCode)
                    .font(.system(.callout, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(12)
            }
            .navigationTitle("Edit Flowchart")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(draftCode)
                        dismiss()
                    }
                }
            }
        }
    }
}
