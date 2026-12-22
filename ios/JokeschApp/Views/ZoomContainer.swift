import SwiftUI
import UIKit

/// Vergrößert den Inhalt wie ein Foto: mit zwei Fingern zoomen, gezoomt mit einem Finger verschieben.
/// Die Anordnung bleibt gleich, alles (auch die Schrift) wird nur größer dargestellt.
struct ZoomContainer<Content: View>: UIViewRepresentable {
    /// true, solange hineingezoomt ist (z. B. um das Wischen zur nächsten Woche abzuschalten)
    @Binding var isZoomed: Bool
    /// Jede Änderung setzt den Zoom zurück
    var resetToken: Int
    var maxScale: CGFloat = 3
    @ViewBuilder var content: () -> Content

    func makeCoordinator() -> Coordinator { Coordinator(isZoomed: $isZoomed) }

    func makeUIView(context: Context) -> ZoomScrollView {
        let scroll = ZoomScrollView()
        scroll.delegate = context.coordinator
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = maxScale
        scroll.bouncesZoom = true
        scroll.alwaysBounceVertical = false
        scroll.alwaysBounceHorizontal = false
        scroll.showsVerticalScrollIndicator = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.backgroundColor = .clear
        // ungezoomt soll das Verschieben die Termine und das Wischen nicht stören
        scroll.panGestureRecognizer.isEnabled = false

        let host = UIHostingController(rootView: content())
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        scroll.addSubview(host.view)
        scroll.content = host.view
        context.coordinator.host = host
        context.coordinator.lastReset = resetToken
        return scroll
    }

    func updateUIView(_ scroll: ZoomScrollView, context: Context) {
        context.coordinator.isZoomed = $isZoomed
        context.coordinator.host?.rootView = content()
        scroll.maximumZoomScale = maxScale
        if context.coordinator.lastReset != resetToken {
            context.coordinator.lastReset = resetToken
            scroll.setZoomScale(1, animated: true)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var isZoomed: Binding<Bool>
        var host: UIHostingController<Content>?
        var lastReset = 0
        private var reported = false

        init(isZoomed: Binding<Bool>) { self.isZoomed = isZoomed }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { host?.view }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            let zoomed = scrollView.zoomScale > 1.01
            scrollView.panGestureRecognizer.isEnabled = zoomed
            guard zoomed != reported else { return }
            reported = zoomed
            // nicht während eines SwiftUI-Updates ändern
            DispatchQueue.main.async { [isZoomed] in isZoomed.wrappedValue = zoomed }
        }
    }
}

final class ZoomScrollView: UIScrollView {
    weak var content: UIView?
    private var lastSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let content, bounds.size != lastSize else { return }
        // neue Größe (z. B. gedreht): Zoom zurück und Inhalt auf die volle Fläche
        lastSize = bounds.size
        setZoomScale(1, animated: false)
        content.frame = CGRect(origin: .zero, size: bounds.size)
        contentSize = bounds.size
    }
}
