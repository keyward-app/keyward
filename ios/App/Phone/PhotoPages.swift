import KeywardKit
import SwiftUI

/// The next photo comes by a swipe.
struct PhotoPages<Page: View>: View {
    let photos: [Attachment]
    @Binding var current: String
    @ViewBuilder let page: (Attachment) -> Page

    var body: some View {
        TabView(selection: $current) {
            ForEach(photos) { page($0).ignoresSafeArea().tag($0.id) }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }
}

struct ZoomImage: UIViewRepresentable {
    let image: UIImage
    let active: Bool
    let tapped: () -> Void

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) {
        view.tapped = tapped
        view.show(image)
        if !active { view.zoomScale = 1 }
    }
}

final class ZoomView: UIScrollView, UIScrollViewDelegate {
    var tapped: () -> Void = {}
    private let picture = UIImageView()
    private var laidOut = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        // At rest the finger belongs to the pages and to the pull that closes them.
        isScrollEnabled = false
        addSubview(picture)
        let twice = UITapGestureRecognizer(target: self, action: #selector(tapTwice))
        twice.numberOfTapsRequired = 2
        let once = UITapGestureRecognizer(target: self, action: #selector(tap))
        once.require(toFail: twice)
        addGestureRecognizer(twice)
        addGestureRecognizer(once)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ image: UIImage) {
        guard picture.image !== image else { return }
        // The small copy gives way to the full one in place: same shape, same zoom.
        let old = picture.image?.size
        picture.image = image
        if let old, abs(old.width / old.height - image.size.width / image.size.height) < 0.02 { return }
        laidOut = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let size = picture.image?.size, bounds.width > 0, bounds.size != laidOut {
            laidOut = bounds.size
            zoomScale = 1
            let fit = min(bounds.width / size.width, bounds.height / size.height)
            picture.frame = CGRect(x: 0, y: 0, width: size.width * fit, height: size.height * fit)
            contentSize = picture.frame.size
        }
        center()
    }

    private func center() {
        let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
        if !isScrollEnabled { contentOffset = CGPoint(x: -x, y: -y) }
    }

    func viewForZooming(in _: UIScrollView) -> UIView? { picture }

    func scrollViewDidZoom(_: UIScrollView) {
        isScrollEnabled = zoomScale > 1.01
        center()
    }

    @objc private func tap() { tapped() }

    @objc private func tapTwice(_ touch: UITapGestureRecognizer) {
        if zoomScale > 1.01 { return setZoomScale(1, animated: true) }
        let at = touch.location(in: picture), side = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
        zoom(to: CGRect(x: at.x - side.width / 2, y: at.y - side.height / 2, width: side.width, height: side.height), animated: true)
    }
}
