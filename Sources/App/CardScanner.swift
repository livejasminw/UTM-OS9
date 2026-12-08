import AVFoundation
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Decoding

enum CardDecoder {
    /// Reads the dot-code strip in an image already cropped to the strip, writing a .raw card.
    static func decode(_ image: CGImage, to dest: URL) -> Bool {
        var strip = image
        if strip.height > strip.width, let rotated = rotate90(strip) {
            strip = rotated
        }
        guard let gray = grayscale(strip) else {
            return false
        }
        let width = strip.width
        let height = strip.height
        return gray.withUnsafeBytes { raw -> Bool in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return false
            }
            return dest.path.withCString { path in
                mb_scan_card_image8(base, UInt32(width), UInt32(height), UInt32(width), path)
            }
        }
    }

    /// Tries the crop and a few looser and tighter variants, since the scanner is sensitive to the margins.
    static func decode(_ image: CGImage, crop: CGRect, to dest: URL) -> Bool {
        let full = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let horizontal = crop.width >= crop.height
        let long = horizontal ? crop.width : crop.height
        let short = horizontal ? crop.height : crop.width
        let pads: [(CGFloat, CGFloat)] = [(0, 0), (0, short * 0.25), (long * 0.01, -short * 0.12), (long * 0.02, short * 0.5)]
        for (padLong, padShort) in pads {
            let variant = horizontal
                ? crop.insetBy(dx: -padLong, dy: -padShort)
                : crop.insetBy(dx: -padShort, dy: -padLong)
            let rect = variant.intersection(full).integral
            guard rect.width > 8, rect.height > 8, let cropped = image.cropping(to: rect) else {
                continue
            }
            if decode(cropped, to: dest) {
                return true
            }
        }
        return false
    }

    static func grayscale(_ image: CGImage) -> Data? {
        let width = image.width
        let height = image.height
        var data = Data(count: width * height)
        let ok = data.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                return false
            }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? data : nil
    }

    static func rotate90(_ image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard let context = CGContext(data: nil, width: height, height: width, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            return nil
        }
        context.translateBy(x: CGFloat(height), y: 0)
        context.rotate(by: .pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

// MARK: - Camera

final class CameraController: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    let session = AVCaptureSession()
    @Published private(set) var ready = false
    @Published private(set) var unavailable = false
    @Published var torchOn = false {
        didSet {
            setTorch(torchOn)
        }
    }
    /// The zoom as the Camera app shows it (1× is the main lens).
    @Published private(set) var displayZoom: CGFloat = 1
    /// Zoom presets in display units that this camera can reach.
    @Published private(set) var zoomPresets: [CGFloat] = []
    var onPhoto: ((UIImage) -> Void)?

    private let output = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private let queue = DispatchQueue(label: "camera")
    private var zoomFactor: CGFloat = 1
    private var minZoom: CGFloat = 1
    private var maxZoom: CGFloat = 1
    private var displayMultiplier: CGFloat = 1
    private weak var previewLayer: AVCaptureVideoPreviewLayer?
    /// An AVCaptureDevice.RotationCoordinator on iOS 17 and later. It keeps the picture upright from the
    /// camera's real position, which a mapping from the screen orientation gets wrong on some devices.
    private var rotationCoordinator: AnyObject?
    private var rotationObservation: NSKeyValueObservation?

    /// True once the rotation coordinator turns the preview, so the view doesn't do it as well.
    var rotatesPreview: Bool {
        rotationCoordinator != nil
    }

    /// Called by the preview view (on the main thread) once its layer exists.
    func attach(_ layer: AVCaptureVideoPreviewLayer) {
        previewLayer = layer
        setUpRotation()
    }

    private func setUpRotation() {
        guard #available(iOS 17, *), rotationCoordinator == nil, let device, let previewLayer else {
            return
        }
        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        rotationCoordinator = coordinator
        rotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.initial, .new]) { [weak self] coordinator, _ in
            let angle = coordinator.videoRotationAngleForHorizonLevelPreview
            DispatchQueue.main.async {
                guard let connection = self?.previewLayer?.connection, connection.isVideoRotationAngleSupported(angle) else {
                    return
                }
                connection.videoRotationAngle = angle
            }
        }
    }

    /// Sets the zoom in display units (1× is the main lens), within what the camera allows.
    func setZoom(display: CGFloat) {
        let factor = min(max(display / displayMultiplier, minZoom), maxZoom)
        displayZoom = factor * displayMultiplier
        queue.async {
            self.zoomFactor = factor
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else {
                return
            }
            device.videoZoomFactor = factor
            device.unlockForConfiguration()
        }
    }

    func start() {
        AVCaptureDevice.requestAccess(for: .video) { granted in
            guard granted else {
                DispatchQueue.main.async {
                    self.unavailable = true
                }
                return
            }
            self.queue.async {
                self.configure()
            }
        }
    }

    private func configure() {
        if device == nil {
            let discovery = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.builtInTripleCamera, .builtInDualWideCamera, .builtInWideAngleCamera],
                mediaType: .video, position: .back)
            guard let device = discovery.devices.first,
                  let input = try? AVCaptureDeviceInput(device: device) else {
                DispatchQueue.main.async {
                    self.unavailable = true
                }
                return
            }
            self.device = device
            session.beginConfiguration()
            session.sessionPreset = .photo
            if session.canAddInput(input) {
                session.addInput(input)
            }
            if session.canAddOutput(output) {
                session.addOutput(output)
            }
            // the dots are tiny: take the largest photos the camera can
            if let best = device.activeFormat.supportedMaxPhotoDimensions.max(by: { $0.width * $0.height < $1.width * $1.height }) {
                output.maxPhotoDimensions = best
            }
            output.maxPhotoQualityPrioritization = .quality
            session.commitConfiguration()

            if (try? device.lockForConfiguration()) != nil {
                if device.isAutoFocusRangeRestrictionSupported {
                    device.autoFocusRangeRestriction = .near
                }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                // Start on the main lens rather than the ultra wide, so the strip shows large. Close up,
                // the camera switches to its macro lens by itself, as in the Camera app.
                let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
                let main = switchOvers.first ?? 1
                minZoom = device.minAvailableVideoZoomFactor
                maxZoom = min(device.maxAvailableVideoZoomFactor, main * 10)
                displayMultiplier = 1 / main
                if #available(iOS 18, *) {
                    displayMultiplier = device.displayVideoZoomFactorMultiplier
                }
                zoomFactor = min(max(main, minZoom), maxZoom)
                device.videoZoomFactor = zoomFactor
                device.unlockForConfiguration()
            }
            let multiplier = displayMultiplier
            let presets = [0.5, 1, 2, 3, 5].map { CGFloat($0) }.filter { $0 / multiplier >= minZoom - 0.001 && $0 / multiplier <= maxZoom + 0.001 }
            let current = zoomFactor * multiplier
            DispatchQueue.main.async {
                self.zoomPresets = presets
                self.displayZoom = current
            }
        }
        session.startRunning()
        DispatchQueue.main.async {
            self.ready = true
            self.setUpRotation()
        }
    }

    func stop() {
        queue.async {
            self.session.stopRunning()
        }
    }

    func capture(orientation: UIInterfaceOrientation) {
        var angle: CGFloat?
        if #available(iOS 17, *), let coordinator = rotationCoordinator as? AVCaptureDevice.RotationCoordinator {
            angle = coordinator.videoRotationAngleForHorizonLevelCapture
        }
        queue.async {
            if let connection = self.output.connection(with: .video) {
                if #available(iOS 17, *), let angle, connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                } else {
                    CameraController.orient(connection, to: orientation)
                }
            }
            let settings = AVCapturePhotoSettings()
            settings.maxPhotoDimensions = self.output.maxPhotoDimensions
            settings.photoQualityPrioritization = .quality
            self.output.capturePhoto(with: settings, delegate: self)
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil, let data = photo.fileDataRepresentation(), let image = UIImage(data: data) else {
            return
        }
        DispatchQueue.main.async {
            self.onPhoto?(image)
        }
    }

    func focus(at devicePoint: CGPoint) {
        queue.async {
            guard let device = self.device, (try? device.lockForConfiguration()) != nil else {
                return
            }
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = devicePoint
                device.focusMode = .autoFocus
            }
            if device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = devicePoint
                device.exposureMode = .autoExpose
            }
            device.unlockForConfiguration()
        }
    }

    private func setTorch(_ on: Bool) {
        queue.async {
            guard let device = self.device, device.hasTorch, (try? device.lockForConfiguration()) != nil else {
                return
            }
            device.torchMode = on ? .on : .off
            device.unlockForConfiguration()
        }
    }

    static func orient(_ connection: AVCaptureConnection, to orientation: UIInterfaceOrientation) {
        if #available(iOS 17, *) {
            let angle: CGFloat
            switch orientation {
            case .landscapeRight: angle = 0
            case .landscapeLeft: angle = 180
            case .portraitUpsideDown: angle = 270
            default: angle = 90
            }
            if connection.isVideoRotationAngleSupported(angle) {
                connection.videoRotationAngle = angle
            }
        } else if connection.isVideoOrientationSupported {
            switch orientation {
            case .landscapeRight: connection.videoOrientation = .landscapeRight
            case .landscapeLeft: connection.videoOrientation = .landscapeLeft
            case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
            default: connection.videoOrientation = .portrait
            }
        }
    }
}

final class CameraPreviewUIView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }

    var onTapDevicePoint: ((CGPoint) -> Void)?
    /// Pinch scale since the pinch began, and whether it just began
    var onPinch: ((CGFloat, Bool) -> Void)?
    weak var camera: CameraController?

    var interfaceOrientation: UIInterfaceOrientation {
        window?.windowScene?.interfaceOrientation ?? .portrait
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        previewLayer.videoGravity = .resizeAspectFill
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        if gesture.state == .began || gesture.state == .changed {
            onPinch?(gesture.scale, gesture.state == .began)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not used")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if camera?.rotatesPreview != true, let connection = previewLayer.connection {
            CameraController.orient(connection, to: interfaceOrientation)
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        onTapDevicePoint?(previewLayer.captureDevicePointConverted(fromLayerPoint: gesture.location(in: self)))
    }
}

struct CameraPreview: UIViewRepresentable {
    let camera: CameraController
    @Binding var orientation: UIInterfaceOrientation

    func makeUIView(context: Context) -> CameraPreviewUIView {
        let view = CameraPreviewUIView()
        view.previewLayer.session = camera.session
        view.camera = camera
        view.onTapDevicePoint = { camera.focus(at: $0) }
        var pinchStart: CGFloat = 1
        view.onPinch = { scale, began in
            if began {
                pinchStart = camera.displayZoom
            }
            camera.setZoom(display: pinchStart * scale)
        }
        camera.attach(view.previewLayer)
        return view
    }

    func updateUIView(_ uiView: CameraPreviewUIView, context: Context) {
        DispatchQueue.main.async {
            orientation = uiView.interfaceOrientation
        }
    }
}

// MARK: - Scanner screen

struct CardScannerView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    /// Called with the saved card
    private let onAdded: ((URL) -> Void)?

    init(onAdded: ((URL) -> Void)? = nil) {
        self.onAdded = onAdded
    }

    @StateObject private var camera = CameraController()
    @State private var orientation: UIInterfaceOrientation = .portrait
    @State private var captured: UIImage?
    @State private var cropRect: CGRect = .zero
    @State private var previewSize: CGSize = .zero
    @State private var working = false
    @State private var failure: String?
    @State private var decodedURL: URL?
    @State private var cardName = ""
    @State private var photoItem: PhotosPickerItem?
    @State private var importingFile = false

    /// The guide box, as a fraction of the preview: wide and thin like the dot strip
    private func guideRect(in size: CGSize) -> CGRect {
        let width = size.width * 0.94
        let height = max(width / 11, 36)
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let image = captured {
                    CropView(image: image, crop: $cropRect)
                        .overlay(alignment: .bottom) {
                            cropControls(image)
                        }
                } else {
                    cameraView
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(captured == nil ? "Scan Card" : "Fit the Box to the Strip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("Choose Photo", systemImage: "photo")
                        }
                        Button {
                            importingFile = true
                        } label: {
                            Label("Choose File", systemImage: "folder")
                        }
                    } label: {
                        Image(systemName: "photo.on.rectangle")
                    }
                }
            }
        }
        .onAppear {
            camera.onPhoto = { image in
                camera.torchOn = false
                show(image, fromCamera: true)
            }
            camera.start()
        }
        .onDisappear {
            camera.torchOn = false
            camera.stop()
        }
        .onChange(of: photoItem) { item in
            guard let item else {
                return
            }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    show(image, fromCamera: false)
                }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else {
                return
            }
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            if let data = try? Data(contentsOf: url), let image = UIImage(data: data) {
                show(image, fromCamera: false)
            }
        }
        .alert("Couldn't Read the Card", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
        .alert("Name This Card", isPresented: Binding(get: { decodedURL != nil }, set: { _ in })) {
            TextField("Card name", text: $cardName)
            Button("Save") {
                saveCard()
            }
        } message: {
            Text("The dot code was read. It will be added to your e-Reader cards.")
        }
    }

    private var cameraView: some View {
        GeometryReader { geo in
            ZStack {
                CameraPreview(camera: camera, orientation: $orientation)
                    .ignoresSafeArea()
                let guide = guideRect(in: geo.size)
                Path { p in
                    p.addRect(CGRect(origin: .zero, size: geo.size))
                    p.addRoundedRect(in: guide, cornerSize: CGSize(width: 4, height: 4))
                }
                .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
                .allowsHitTesting(false)
                RoundedRectangle(cornerRadius: 4)
                    .stroke(Color.yellow, lineWidth: 2)
                    .frame(width: guide.width, height: guide.height)
                    .position(x: guide.midX, y: guide.midY)
                    .allowsHitTesting(false)
                VStack {
                    Text("Fill the yellow box with the dot strip. Pinch or pick a zoom, tap to focus.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                        .padding()
                    Spacer()
                    if camera.zoomPresets.count > 1 {
                        HStack(spacing: 10) {
                            ForEach(camera.zoomPresets, id: \.self) { preset in
                                let selected = abs(camera.displayZoom - preset) < 0.05
                                Button {
                                    camera.setZoom(display: preset)
                                } label: {
                                    Text(selected ? String(format: "%g×", (camera.displayZoom * 10).rounded() / 10) : String(format: "%g", preset))
                                        .font(.footnote.bold())
                                        .foregroundStyle(selected ? Color.yellow : Color.white)
                                        .frame(width: 40, height: 40)
                                        .background(.black.opacity(0.5), in: Circle())
                                }
                            }
                        }
                        .padding(.bottom, 12)
                    }
                    HStack(spacing: 40) {
                        Button {
                            camera.torchOn.toggle()
                        } label: {
                            Image(systemName: camera.torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                                .font(.title2)
                                .frame(width: 56, height: 56)
                                .background(.black.opacity(0.4), in: Circle())
                        }
                        Button {
                            previewSize = geo.size
                            camera.capture(orientation: orientation)
                        } label: {
                            Circle()
                                .fill(Color.white)
                                .frame(width: 72, height: 72)
                                .overlay(Circle().stroke(Color.black.opacity(0.3), lineWidth: 3).padding(4))
                        }
                        .disabled(!camera.ready)
                        Color.clear.frame(width: 56, height: 56)
                    }
                    .foregroundStyle(.white)
                    .padding(.bottom, 24)
                }
                if camera.unavailable {
                    Text("The camera isn't available. Allow camera access in Settings, or choose a photo instead.")
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
            .onAppear {
                previewSize = geo.size
            }
        }
    }

    private func cropControls(_ image: UIImage) -> some View {
        HStack(spacing: 16) {
            Button {
                captured = nil
                camera.start()
            } label: {
                Label("Retake", systemImage: "camera")
            }
            Button {
                rotate(image)
            } label: {
                Label("Rotate", systemImage: "rotate.right")
            }
            Button {
                readCard(image)
            } label: {
                if working {
                    ProgressView()
                } else {
                    Label("Read Card", systemImage: "checkmark.circle.fill")
                        .bold()
                }
            }
            .disabled(working)
        }
        .buttonStyle(.borderedProminent)
        .padding()
    }

    private func show(_ image: UIImage, fromCamera: Bool) {
        guard let cg = image.cgImageUp else {
            return
        }
        let upright = UIImage(cgImage: cg)
        let size = CGSize(width: cg.width, height: cg.height)
        if fromCamera, previewSize.width > 0 {
            // map the guide box from the aspect-filled preview onto the photo
            let scale = max(previewSize.width / size.width, previewSize.height / size.height)
            let offset = CGPoint(x: (previewSize.width - size.width * scale) / 2, y: (previewSize.height - size.height * scale) / 2)
            let guide = guideRect(in: previewSize)
            cropRect = CGRect(x: (guide.minX - offset.x) / scale, y: (guide.minY - offset.y) / scale,
                              width: guide.width / scale, height: guide.height / scale)
                .intersection(CGRect(origin: .zero, size: size))
        } else {
            // an imported scan is often just the strip already
            cropRect = CGRect(origin: .zero, size: size)
        }
        camera.stop()
        captured = upright
    }

    private func rotate(_ image: UIImage) {
        guard let cg = image.cgImage, let rotated = CardDecoder.rotate90(cg) else {
            return
        }
        let height = CGFloat(cg.height)
        // the crop box turns with the picture
        cropRect = CGRect(x: height - cropRect.maxY, y: cropRect.minX, width: cropRect.height, height: cropRect.width)
        captured = UIImage(cgImage: rotated)
    }

    private func readCard(_ image: UIImage) {
        guard let cg = image.cgImage else {
            return
        }
        working = true
        let crop = cropRect
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".raw")
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = CardDecoder.decode(cg, crop: crop, to: temp)
            DispatchQueue.main.async {
                working = false
                if ok {
                    cardName = "Card \(library.cards.count + 1)"
                    decodedURL = temp
                } else {
                    failure = "The dots couldn't be read. Make the box hug the strip, including the black blocks at both ends, and try again in even light with the strip in sharp focus. A flatbed scan at 1200 dpi works best."
                }
            }
        }
    }

    private func saveCard() {
        guard let temp = decodedURL else {
            return
        }
        let base = cardName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        let dest = library.uniqueURL(in: library.cardsDir, base: base.isEmpty ? "Card" : base, ext: "raw")
        do {
            try FileManager.default.moveItem(at: temp, to: dest)
        } catch {
            failure = error.localizedDescription
            decodedURL = nil
            return
        }
        decodedURL = nil
        library.refresh()
        library.message = "\(dest.deletingPathExtension().lastPathComponent) added to your e-Reader cards."
        if let onAdded {
            onAdded(dest)
        } else {
            dismiss()
        }
    }
}

// MARK: - Crop

/// Shows the photo with a box that can be moved, and resized from its corners and edges.
struct CropView: View {
    let image: UIImage
    @Binding var crop: CGRect

    @State private var dragStart: CGRect?

    var body: some View {
        GeometryReader { geo in
            let imageSize = image.size
            let fit = min(geo.size.width / imageSize.width, geo.size.height / imageSize.height)
            let shown = CGSize(width: imageSize.width * fit, height: imageSize.height * fit)
            let origin = CGPoint(x: (geo.size.width - shown.width) / 2, y: (geo.size.height - shown.height) / 2)
            let box = CGRect(x: origin.x + crop.minX * fit, y: origin.y + crop.minY * fit,
                             width: crop.width * fit, height: crop.height * fit)
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .frame(width: shown.width, height: shown.height)
                    .offset(x: origin.x, y: origin.y)
                Rectangle()
                    .stroke(Color.yellow, lineWidth: 2)
                    .frame(width: box.width, height: box.height)
                    .offset(x: box.minX, y: box.minY)
                    .contentShape(Rectangle())
                    .gesture(dragGesture(fit: fit, imageSize: imageSize) { start, t in
                        start.offsetBy(dx: t.width, dy: t.height)
                    })
                ForEach(Handle.allCases, id: \.self) { handle in
                    Circle()
                        .fill(Color.yellow)
                        .frame(width: 26, height: 26)
                        .position(handle.point(in: box))
                        .gesture(dragGesture(fit: fit, imageSize: imageSize) { start, t in
                            handle.resize(start, by: t)
                        })
                }
                // a magnified view of the strip ends, so the box can be fitted closely
                magnifier()
                    .offset(x: 8, y: 8)
            }
        }
    }

    private func magnifier() -> some View {
        HStack(spacing: 8) {
            endView(at: CGPoint(x: crop.minX, y: crop.midY))
            endView(at: CGPoint(x: crop.maxX, y: crop.midY))
        }
    }

    private func endView(at point: CGPoint) -> some View {
        let side = max(crop.height * 2.2, 40)
        let region = CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
        let sub = image.cgImage?.cropping(to: region.integral)
        return Group {
            if let sub {
                Image(uiImage: UIImage(cgImage: sub))
                    .resizable()
                    .interpolation(.none)
                    .frame(width: 96, height: 96)
                    .overlay(Rectangle().stroke(Color.white, lineWidth: 1))
            }
        }
    }

    private func dragGesture(fit: CGFloat, imageSize: CGSize, _ change: @escaping (CGRect, CGSize) -> CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = dragStart ?? crop
                if dragStart == nil {
                    dragStart = crop
                }
                let t = CGSize(width: value.translation.width / fit, height: value.translation.height / fit)
                var next = change(start, t).standardized
                next = next.intersection(CGRect(origin: .zero, size: imageSize))
                if next.width > 8, next.height > 4 {
                    crop = next
                }
            }
            .onEnded { _ in
                dragStart = nil
            }
    }

    enum Handle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight, top, bottom, left, right

        func point(in r: CGRect) -> CGPoint {
            switch self {
            case .topLeft: return CGPoint(x: r.minX, y: r.minY)
            case .topRight: return CGPoint(x: r.maxX, y: r.minY)
            case .bottomLeft: return CGPoint(x: r.minX, y: r.maxY)
            case .bottomRight: return CGPoint(x: r.maxX, y: r.maxY)
            case .top: return CGPoint(x: r.midX, y: r.minY)
            case .bottom: return CGPoint(x: r.midX, y: r.maxY)
            case .left: return CGPoint(x: r.minX, y: r.midY)
            case .right: return CGPoint(x: r.maxX, y: r.midY)
            }
        }

        func resize(_ r: CGRect, by t: CGSize) -> CGRect {
            var minX = r.minX
            var minY = r.minY
            var maxX = r.maxX
            var maxY = r.maxY
            switch self {
            case .topLeft: minX += t.width; minY += t.height
            case .topRight: maxX += t.width; minY += t.height
            case .bottomLeft: minX += t.width; maxY += t.height
            case .bottomRight: maxX += t.width; maxY += t.height
            case .top: minY += t.height
            case .bottom: maxY += t.height
            case .left: minX += t.width
            case .right: maxX += t.width
            }
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
    }
}
