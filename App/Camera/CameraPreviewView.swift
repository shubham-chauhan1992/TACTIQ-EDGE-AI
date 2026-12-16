import AVFoundation
import SwiftUI

/// UIKit-backed live camera preview.
struct CameraPreviewView: UIViewRepresentable {
    let controller: CaptureController

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.backgroundColor = .black
        v.previewLayer.session = controller.session
        // Aspect-fit so the coach sees the entire captured frame, i.e. exactly
        // what is recorded and analysed (no hidden cropped edges of the pitch).
        v.previewLayer.videoGravity = .resizeAspect
        controller.attachPreview(v.previewLayer)
        return v
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}
}
