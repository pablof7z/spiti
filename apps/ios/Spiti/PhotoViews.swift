import PhotosUI
import SwiftUI
import UIKit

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

struct PhotoLightboxView: View {
    let image: UIImage?
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topTrailing) {
                Color.black
                    .opacity(max(0, 1 - abs(dragOffset) / max(geometry.size.height, 1)))
                    .ignoresSafeArea()

                if let image {
                    ZoomablePhoto(image: image, title: title, onDrag: { dragOffset = $0 }, onDragEnd: { shouldClose in
                        if shouldClose {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                                dragOffset = geometry.size.height
                            } completion: {
                                dismiss()
                            }
                        } else {
                            withAnimation(reduceMotion ? nil : .spring(duration: 0.26)) {
                                dragOffset = 0
                            }
                        }
                    })
                    .ignoresSafeArea()
                    .offset(y: dragOffset)
                } else {
                    ContentUnavailableView(
                        "Photo unavailable",
                        systemImage: "photo",
                        description: Text("This photo may still be syncing from another household device.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                HStack {
                    if let image {
                        ShareLink(item: Image(uiImage: image), preview: SharePreview(title.isEmpty ? "Photo" : title, image: Image(uiImage: image))) {
                            Image(systemName: "square.and.arrow.up")
                                .frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Share photo")
                    }

                    Spacer()

                    Button(action: { dismiss() }) {
                        Image(systemName: "xmark")
                            .frame(width: 44, height: 44)
                    }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close photo")
                }
                .buttonBorderShape(.circle)
                .buttonStyle(.glass)
                .padding(.horizontal)
                .padding(.top, 8)
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationBackground(.clear)
        .accessibilityAction(.escape) { dismiss() }
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage
    let title: String
    let onDrag: (CGFloat) -> Void
    let onDragEnd: (Bool) -> Void

    func makeUIView(context: Context) -> PhotoScrollView {
        PhotoScrollView()
    }

    func updateUIView(_ view: PhotoScrollView, context: Context) {
        view.setImage(image, title: title)
        view.onDrag = onDrag
        view.onDragEnd = onDragEnd
    }
}

private final class PhotoScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let photo = UIImageView()
    private var fittedBounds: CGSize = .zero
    var onDrag: ((CGFloat) -> Void)?
    var onDragEnd: ((Bool) -> Void)?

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
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPhoto() }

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
