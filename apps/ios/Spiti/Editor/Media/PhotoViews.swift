import Observation
import SpitiMarkdown
import SpitiDesignSystem
import PhotosUI
import SwiftUI
import UIKit
import SpitiCore

#if !targetEnvironment(macCatalyst)
struct CameraPhotoPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.allowsEditing = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraPhotoPicker
        init(_ parent: CameraPhotoPicker) { self.parent = parent }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage {
                parent.onCapture(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif

struct PhotoLightboxItem: Identifiable {
    let id = UUID()
    let assetPath: String
    let alt: String
}

struct PhotoLightboxSession: Identifiable {
    let id = UUID()
    let items: [PhotoLightboxItem]
    let initialIndex: Int
}

enum LightboxContent: Identifiable {
    case photos(PhotoLightboxSession, store: WorkspaceStore)
    case mermaid(code: String, allowsEditing: Bool, onRequestEdit: (() -> Void)?)

    var id: UUID {
        switch self {
        case .photos(let session, _): return session.id
        case .mermaid: return Self.mermaidID
        }
    }

    private static let mermaidID = UUID()
}

struct LightboxContentView: View {
    let content: LightboxContent
    var onDismissWithAction: ((@escaping () -> Void) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch content {
        case .photos(let session, let store):
            PhotoLightboxView(
                session: session,
                imageLoader: { [weak store] assetPath in
                    store?.image(for: assetPath)
                }
            )
            .id(session.id)
        case .mermaid(let code, let allowsEditing, let onRequestEdit):
            MermaidLightboxHostView(
                code: code,
                allowsEditing: allowsEditing,
                onRequestEdit: onRequestEdit.map { action in
                    {
                        if let onDismissWithAction {
                            onDismissWithAction(action)
                        } else {
                            action()
                            dismiss()
                        }
                    }
                }
            )
        }
    }
}

private struct MermaidLightboxHostView: View {
    let code: String
    let allowsEditing: Bool
    let onRequestEdit: (() -> Void)?

    var body: some View {
        if let spec = MermaidFlowchartParser.parse(code) {
            let layout = MermaidFlowchartLayout.compute(for: spec)
            MermaidLightboxView(
                layout: layout,
                spec: spec,
                allowsEditing: allowsEditing,
                onRequestEdit: onRequestEdit
            )
        } else {
            ContentUnavailableView(
                "Diagram unavailable",
                systemImage: "flowchart",
                description: Text("This Mermaid flowchart could not be parsed.")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

#if targetEnvironment(macCatalyst)
@MainActor
enum MacSceneActivator {
    static func activateOrOpen(sceneID: String, openWindow: OpenWindowAction) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if windowScene.session.userInfo?["com.apple.SwiftUI.sceneID"] as? String == sceneID {
                UIApplication.shared.requestSceneSessionActivation(
                    windowScene.session,
                    userActivity: nil,
                    options: nil,
                    errorHandler: nil
                )
                return
            }
        }
        openWindow(id: sceneID)
    }
}

final class WeakObjectBox<Object: AnyObject> {
    weak var value: Object?
    init(_ value: Object) {
        self.value = value
    }
}

enum MacLightboxContent: Identifiable {
    case photos(id: UUID, session: PhotoLightboxSession, store: WeakObjectBox<WorkspaceStore>)
    case mermaid(id: UUID, code: String, allowsEditing: Bool, onRequestEdit: (() -> Void)?)

    var id: UUID {
        switch self {
        case .photos(let id, _, _): return id
        case .mermaid(let id, _, _, _): return id
        }
    }
}

@MainActor
@Observable
final class MacLightboxPresenter {
    static let shared = MacLightboxPresenter()
    private(set) var activeContent: MacLightboxContent?

    func present(_ content: LightboxContent) {
        switch content {
        case .photos(let session, let store):
            activeContent = .photos(id: session.id, session: session, store: WeakObjectBox(store))
        case .mermaid(let code, let allowsEditing, let onRequestEdit):
            activeContent = .mermaid(
                id: UUID(),
                code: code,
                allowsEditing: allowsEditing,
                onRequestEdit: onRequestEdit
            )
        }
    }

    func clear(ifID id: UUID?) {
        guard let id, activeContent?.id == id else { return }
        activeContent = nil
    }
}
#endif

struct PhotoLightboxView: View {
    let session: PhotoLightboxSession
    let imageLoader: (String) -> UIImage?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var currentIndex: Int
    @State private var scrolledIndex: Int?
    @State private var dragOffset: CGFloat = 0
    @State private var isCurrentPageZoomed = false

    init(session: PhotoLightboxSession, imageLoader: @escaping (String) -> UIImage?) {
        self.session = session
        self.imageLoader = imageLoader
        let clamped = session.items.isEmpty
            ? 0
            : max(0, min(session.initialIndex, session.items.count - 1))
        _currentIndex = State(initialValue: clamped)
        _scrolledIndex = State(initialValue: clamped)
    }

    private var currentItem: PhotoLightboxItem? {
        guard session.items.indices.contains(currentIndex) else { return nil }
        return session.items[currentIndex]
    }

    private var currentImage: UIImage? {
        currentItem.flatMap { imageLoader($0.assetPath) }
    }

    private var hasMultipleItems: Bool {
        session.items.count > 1
    }

    private var canStepBackward: Bool {
        currentIndex > 0
    }

    private var canStepForward: Bool {
        currentIndex + 1 < session.items.count
    }

    private var trimmedCaption: String {
        currentItem?.alt.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                    .opacity(max(0, 1 - abs(dragOffset) / max(geometry.size.height, 1)))
                    .ignoresSafeArea()

                if session.items.isEmpty {
                    unavailableView
                } else if hasMultipleItems {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(Array(session.items.enumerated()), id: \.offset) { index, item in
                                pageView(for: item, index: index, viewportHeight: geometry.size.height)
                                    .containerRelativeFrame([.horizontal, .vertical])
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .scrollTargetBehavior(.paging)
                    .scrollPosition(id: $scrolledIndex)
                    .scrollDisabled(isCurrentPageZoomed)
                    .ignoresSafeArea()
                    .offset(y: dragOffset)
                } else if let item = currentItem {
                    pageView(for: item, index: 0, viewportHeight: geometry.size.height)
                        .ignoresSafeArea()
                        .offset(y: dragOffset)
                }

                VStack {
                    topBar
                    Spacer()
                    if !trimmedCaption.isEmpty {
                        Text(trimmedCaption)
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.92))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .background(.black.opacity(0.55), in: Capsule())
                            .padding(.horizontal, 24)
                            .padding(.bottom, 20)
                            .accessibilityIdentifier("photo-lightbox-caption")
                    }
                }

                if hasMultipleItems {
                    HStack {
                        Button {
                            step(by: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.title3.weight(.semibold))
                                .frame(width: 44, height: 44)
                        }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                        .disabled(!canStepBackward)
                        .opacity(canStepBackward ? 1 : 0)
                        .accessibilityLabel("Previous photo")
                        .accessibilityIdentifier("photo-lightbox-prev")

                        Spacer()

                        Button {
                            step(by: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                                .font(.title3.weight(.semibold))
                                .frame(width: 44, height: 44)
                        }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                        .disabled(!canStepForward)
                        .opacity(canStepForward ? 1 : 0)
                        .accessibilityLabel("Next photo")
                        .accessibilityIdentifier("photo-lightbox-next")
                    }
                    .buttonBorderShape(.circle)
                    .buttonStyle(.glass)
                    .padding(.horizontal, 16)
                }
            }
        }
        .onChange(of: scrolledIndex) { _, newValue in
            if let newValue, session.items.indices.contains(newValue), newValue != currentIndex {
                currentIndex = newValue
            }
        }
        .onChange(of: currentIndex) { _, _ in
            isCurrentPageZoomed = false
            dragOffset = 0
        }
        .environment(\.colorScheme, .dark)
        .presentationBackground(.clear)
        .accessibilityAction(.escape) { dismiss() }
        .accessibilityIdentifier("photo-lightbox")
    }

    private var topBar: some View {
        HStack {
            if let image = currentImage, let item = currentItem {
                ShareLink(
                    item: Image(uiImage: image),
                    preview: SharePreview(item.alt.isEmpty ? "Photo" : item.alt, image: Image(uiImage: image))
                ) {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Share photo")
            } else {
                Color.clear
                    .frame(width: 44, height: 44)
            }

            Spacer()

            if hasMultipleItems {
                Text("\(currentIndex + 1) / \(session.items.count)")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .accessibilityLabel("Photo \(currentIndex + 1) of \(session.items.count)")
                    .accessibilityIdentifier("photo-lightbox-counter")
            }

            Spacer()

            Button(action: { dismiss() }) {
                Image(systemName: "xmark")
                    .frame(width: 44, height: 44)
            }
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close photo")
            .accessibilityIdentifier("photo-lightbox-close")
        }
        .buttonBorderShape(.circle)
        .buttonStyle(.glass)
        .padding(.horizontal)
        .padding(.top, 8)
    }

    @ViewBuilder
    private func pageView(for item: PhotoLightboxItem, index: Int, viewportHeight: CGFloat) -> some View {
        if let image = imageLoader(item.assetPath) {
            ZoomablePhoto(
                image: image,
                title: item.alt,
                isActivePage: index == currentIndex,
                onDrag: { dragOffset = $0 },
                onDragEnd: { shouldClose in
                    if shouldClose {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                            dragOffset = viewportHeight
                        } completion: {
                            dismiss()
                        }
                    } else {
                        withAnimation(reduceMotion ? nil : .spring(duration: 0.26)) {
                            dragOffset = 0
                        }
                    }
                },
                onZoomStateChanged: { zoomed in
                    if index == currentIndex, isCurrentPageZoomed != zoomed {
                        isCurrentPageZoomed = zoomed
                    }
                }
            )
        } else {
            unavailableView
        }
    }

    private var unavailableView: some View {
        ContentUnavailableView(
            "Photo unavailable",
            systemImage: "photo",
            description: Text("This photo may still be syncing from another household device.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func step(by delta: Int) {
        let target = max(0, min(session.items.count - 1, currentIndex + delta))
        guard target != currentIndex else { return }
        currentIndex = target
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            scrolledIndex = target
        }
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage
    let title: String
    let isActivePage: Bool
    let onDrag: (CGFloat) -> Void
    let onDragEnd: (Bool) -> Void
    let onZoomStateChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PhotoScrollView {
        PhotoScrollView()
    }

    func updateUIView(_ view: PhotoScrollView, context: Context) {
        view.setImage(image, title: title)
        view.onDrag = onDrag
        view.onDragEnd = onDragEnd
        view.onZoomStateChanged = onZoomStateChanged
        view.setActivePage(isActivePage)
    }
}

private final class PhotoScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let photo = UIImageView()
    private var fittedBounds: CGSize = .zero
    private var lastReportedZoomed: Bool?
    private var wasActivePage = true
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: ((Bool) -> Void)?
    var onZoomStateChanged: ((Bool) -> Void)?

    init() {
        super.init(frame: .zero)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 4
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        photo.contentMode = .scaleAspectFit
        photo.isAccessibilityElement = true
        photo.accessibilityTraits = .image
        addSubview(photo)

        let dismissPan = UIPanGestureRecognizer(target: self, action: #selector(dragToDismiss))
        dismissPan.maximumNumberOfTouches = 1
        dismissPan.delegate = self
        addGestureRecognizer(dismissPan)
        panGestureRecognizer.require(toFail: dismissPan)

        let zoomTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
        zoomTap.numberOfTapsRequired = 2
        addGestureRecognizer(zoomTap)
        photo.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Toggle zoom") { [weak self] _ in
            guard let self else { return false }
            setZoomScale(isFitted ? 2.5 : minimumZoomScale, animated: !UIAccessibility.isReduceMotionEnabled)
            return true
        }]
    }

    required init?(coder: NSCoder) { nil }

    func setImage(_ image: UIImage, title: String) {
        photo.accessibilityLabel = title.isEmpty ? "Photo" : title
        guard photo.image !== image else { return }
        photo.image = image
        fittedBounds = .zero
        setNeedsLayout()
    }

    func setActivePage(_ isActive: Bool) {
        if wasActivePage && !isActive {
            setZoomScale(minimumZoomScale, animated: false)
            centerPhoto()
            if contentSize.width > 0 && contentSize.height > 0 {
                contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            }
            lastReportedZoomed = false
        }
        wasActivePage = isActive
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0,
              let image = photo.image, image.size.width > 0, image.size.height > 0 else { return }
        if fittedBounds != bounds.size {
            fittedBounds = bounds.size
            setZoomScale(minimumZoomScale, animated: false)
            let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            photo.frame = CGRect(origin: .zero, size: size)
            contentSize = size
            centerPhoto()
            contentOffset = CGPoint(x: -contentInset.left, y: -contentInset.top)
            reportZoomStateIfNeeded()
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerPhoto()
        reportZoomStateIfNeeded()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        reportZoomStateIfNeeded()
    }

    private func reportZoomStateIfNeeded() {
        let zoomed = !isFitted
        guard lastReportedZoomed != zoomed else { return }
        lastReportedZoomed = zoomed
        onZoomStateChanged?(zoomed)
    }

    private func centerPhoto() {
        let horizontal = max(0, (bounds.width - contentSize.width) / 2)
        let vertical = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: vertical, left: horizontal, bottom: vertical, right: horizontal)
    }

    private var isFitted: Bool { zoomScale <= minimumZoomScale + 0.01 && !isZooming }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer !== panGestureRecognizer, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
            return super.gestureRecognizerShouldBegin(gestureRecognizer)
        }
        let velocity = pan.velocity(in: nil)
        return isFitted && velocity.y > abs(velocity.x)
    }

    @objc private func dragToDismiss(_ gesture: UIPanGestureRecognizer) {
        let distance = max(0, gesture.translation(in: nil).y)
        switch gesture.state {
        case .began, .changed:
            onDrag?(distance)
        case .ended:
            let threshold = min(140, bounds.height * 0.23)
            let flickedDown = distance > 24 && gesture.velocity(in: nil).y > 850
            onDragEnd?(distance > threshold || flickedDown)
        case .cancelled, .failed:
            onDragEnd?(false)
        default:
            break
        }
    }

    @objc private func toggleZoom(_ gesture: UITapGestureRecognizer) {
        let animated = !UIAccessibility.isReduceMotionEnabled
        if isFitted {
            let focus = gesture.location(in: photo)
            let scale: CGFloat = 2.5
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            zoom(to: CGRect(x: focus.x - size.width / 2, y: focus.y - size.height / 2,
                            width: size.width, height: size.height), animated: animated)
        } else {
            setZoomScale(minimumZoomScale, animated: animated)
        }
    }
}
