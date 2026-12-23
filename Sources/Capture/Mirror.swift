import AVFoundation
import SwiftUI

/// The camera, only while this tab is open. Nothing is recorded.
struct MirrorTab: View {
    @State private var state = AVCaptureDevice.authorizationStatus(for: .video)
    var body: some View {
        if state == .authorized {
            CameraView().clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).frame(width: 320)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "web.camera").font(.system(size: 26, weight: .medium)).foregroundStyle(Look.dim)
                Text("Check how you look before a call").font(.system(size: 13, weight: .semibold))
                Text("Nothing is recorded.").font(.system(size: 12)).foregroundStyle(Look.dim)
                Pill(state == .notDetermined ? "Allow Camera" : "Open System Settings") {
                    if state == .notDetermined {
                        AVCaptureDevice.requestAccess(for: .video) { _ in
                            DispatchQueue.main.async { state = AVCaptureDevice.authorizationStatus(for: .video) }
                        }
                    } else {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
                    }
                }
                .padding(.top, 4)
            }
        }
    }
}

struct CameraView: NSViewRepresentable {
    final class Preview: NSView {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "perch.camera")
        override init(frame: NSRect) {
            super.init(frame: frame)
            let l = AVCaptureVideoPreviewLayer(session: session)
            l.videoGravity = .resizeAspectFill
            layer = l
            wantsLayer = true
            if let d = AVCaptureDevice.default(for: .video), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i) {
                session.addInput(i)
            }
            l.connection?.automaticallyAdjustsVideoMirroring = false
            l.connection?.isVideoMirrored = true
            queue.async { [session] in session.startRunning() }
        }
        required init?(coder: NSCoder) { fatalError() }
        func stop() { queue.async { [session] in session.stopRunning() } }
    }
    func makeNSView(context: Context) -> Preview { Preview(frame: .zero) }
    func updateNSView(_ v: Preview, context: Context) {}
    static func dismantleNSView(_ v: Preview, coordinator: ()) { v.stop() }
}
