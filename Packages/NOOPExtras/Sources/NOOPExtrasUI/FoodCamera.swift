#if os(iOS)
import AVFoundation
import NOOPExtras
import SwiftUI
import UIKit

/// The camera inside the app: a photo of the meal, or the barcode on the package. Switch at the bottom.
struct FoodCamera: View {
    enum Mode: Hashable, Identifiable { case photo, barcode; var id: Self { self } }

    let meal: MealType
    let photo: (UIImage) -> Void
    /// The food was logged from its barcode.
    let logged: () -> Void
    @State var mode: Mode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @StateObject private var camera = CameraSession()
    @State private var code: ScannedCode?

    struct ScannedCode: Identifiable { let id = UUID(); var value: String? }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.state {
            case .ready: CameraPreview(session: camera.session).ignoresSafeArea()
            case .starting: ProgressView().tint(.white)
            case .denied: blocked
            case .failed: Text("The camera is not available.").foregroundStyle(.white)
            }
            if mode == .barcode, camera.state == .ready {
                RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.9), lineWidth: 3)
                    .frame(width: 280, height: 150).accessibilityHidden(true)
            }
            VStack(spacing: 20) {
                HStack {
                    round("xmark", "Close") { dismiss() }
                    Spacer()
                    if camera.hasTorch { round(camera.torch ? "bolt.fill" : "bolt.slash", camera.torch ? "Turn light off" : "Turn light on") { camera.toggleTorch() } }
                }
                Spacer()
                if mode == .photo { shutter } else {
                    Button("Type the number") { code = ScannedCode(value: nil) }
                        .font(.body.weight(.medium)).foregroundStyle(.white)
                        .padding(.horizontal, 20).frame(minHeight: 44)
                        .background(.black.opacity(0.5), in: Capsule())
                        .frame(height: 76)
                }
                Picker("Camera", selection: $mode) {
                    Text("Photo").tag(Mode.photo)
                    Text("Barcode").tag(Mode.barcode)
                }
                .pickerStyle(.segmented).frame(maxWidth: 260)
                .accessibilityIdentifier("camera-mode")
            }
            .padding(20)
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden()
        .task { await camera.start() }
        .onDisappear { camera.stop() }
        .onChange(of: camera.code) { _, found in
            guard mode == .barcode, code == nil, let found else { return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            code = ScannedCode(value: found)
        }
        .onChange(of: mode) { camera.code = nil }   // one seen while taking a photo does not count
        .onChange(of: camera.photo) { _, image in if let image { photo(image) } }
        .sheet(item: $code, onDismiss: { camera.code = nil }) { found in
            BarcodeSheet(meal: meal, code: found.value, logged: logged).presentationDetents([.medium, .large])
        }
    }

    private var shutter: some View {
        Button { camera.take() } label: {
            Circle().fill(.white).frame(width: 62, height: 62)
                .padding(5).overlay(Circle().strokeBorder(.white, lineWidth: 3)).frame(width: 76, height: 76)
        }
        .disabled(camera.state != .ready || camera.taking)
        .opacity(camera.taking ? 0.5 : 1)
        .accessibilityLabel("Take photo").accessibilityIdentifier("camera-shutter")
    }

    private var blocked: some View {
        VStack(spacing: 16) {
            Text("NOOP can't use the camera.").foregroundStyle(.white)
            Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                .buttonStyle(.bordered).tint(.white)
        }
    }

    private func round(_ icon: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.body.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(.black.opacity(0.5), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// One session for photos and barcodes. AVFoundation work runs on its own queue; what the screen shows changes on the main thread.
private final class CameraSession: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
    enum State { case starting, ready, denied, failed }

    @Published var state = State.starting
    @Published var code: String?
    @Published var photo: UIImage?
    @Published var taking = false
    @Published var torch = false
    @Published var hasTorch = false

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "noop.food-camera")
    private let output = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private var rotation: AVCaptureDevice.RotationCoordinator?

    @MainActor func start() async {
        guard await AVCaptureDevice.requestAccess(for: .video) else { state = .denied; return }
        let ready = await withCheckedContinuation { done in queue.async { done.resume(returning: self.configure()) } }
        hasTorch = device?.hasTorch == true
        state = ready ? .ready : .failed
        run()
    }

    private func configure() -> Bool {
        if session.inputs.isEmpty {
            // The virtual cameras switch to the close-up lens by themselves, which small barcodes need.
            let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
                                                         mediaType: .video, position: .back).devices.first
            guard let found, let input = try? AVCaptureDeviceInput(device: found) else { return false }
            let codes = AVCaptureMetadataOutput()
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            session.sessionPreset = .photo
            guard session.canAddInput(input), session.canAddOutput(output), session.canAddOutput(codes) else { return false }
            session.addInput(input); session.addOutput(output); session.addOutput(codes)
            codes.setMetadataObjectsDelegate(self, queue: .main)
            codes.metadataObjectTypes = [.ean13, .ean8, .upce].filter(codes.availableMetadataObjectTypes.contains)
            // The virtual cameras start at the ultra-wide lens; show the normal field of view instead.
            if let normal = found.virtualDeviceSwitchOverVideoZoomFactors.first, (try? found.lockForConfiguration()) != nil {
                found.videoZoomFactor = CGFloat(truncating: normal)
                found.unlockForConfiguration()
            }
            device = found
            rotation = AVCaptureDevice.RotationCoordinator(device: found, previewLayer: nil)
        }
        return true
    }

    /// Starts after the configuration is committed, and is safe to call again.
    private func run() { queue.async { if !self.session.inputs.isEmpty, !self.session.isRunning { self.session.startRunning() } } }
    func stop() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    func take() {
        guard !taking else { return }
        taking = true
        queue.async {
            if let angle = self.rotation?.videoRotationAngleForHorizonLevelCapture,
               let c = self.output.connection(with: .video), c.isVideoRotationAngleSupported(angle) { c.videoRotationAngle = angle }
            self.output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    func toggleTorch() {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        device.torchMode = torch ? .off : .on
        device.unlockForConfiguration()
        torch.toggle()
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto shot: AVCapturePhoto, error: Error?) {
        let image = shot.fileDataRepresentation().flatMap(UIImage.init(data:))
        DispatchQueue.main.async { self.taking = false; self.photo = image }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard code == nil, let value = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        code = value
    }
}

private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class Layer: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }

    func makeUIView(context: Context) -> Layer {
        let view = Layer()
        let layer = view.layer as? AVCaptureVideoPreviewLayer
        layer?.session = session
        layer?.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ view: Layer, context: Context) {}
}
#endif
