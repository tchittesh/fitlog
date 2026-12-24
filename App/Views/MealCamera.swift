import ARKit
import FitnessCore
import SceneKit
import SwiftUI

struct MealInput {
    var image: UIImage?
    var scale: PhotoScale?
    var text = ""
}

/// Camera that finds the table, so the photo comes with real-world scale.
struct MealCamera: View {
    var done: (MealInput?) -> Void
    @State private var model = MealCameraModel()
    var body: some View {
        ZStack {
            MealARView(model: model).ignoresSafeArea()
            Image(systemName: "plus").font(.title).foregroundStyle(.white).shadow(radius: 3).accessibilityHidden(true)
            VStack {
                HStack {
                    Button("Cancel") { done(nil) }.buttonStyle(.bordered).tint(.white)
                    Spacer()
                }
                Text(model.status).font(.callout.weight(.medium)).padding(10).background(.ultraThinMaterial, in: .capsule)
                Spacer()
                Button { if let input = model.capture() { done(input) } } label: {
                    Circle().fill(.white).frame(width: 72, height: 72).overlay { Circle().stroke(model.hasTable ? .green : .gray, lineWidth: 5).padding(-6) }
                }
                .accessibilityLabel("Take photo")
            }
            .padding()
        }
    }
}

@MainActor @Observable
final class MealCameraModel: NSObject {
    @ObservationIgnored weak var view: ARSCNView?
    private(set) var hasTable = false
    private(set) var status = "Point at the plate and move slowly"
    @ObservationIgnored private var timer: Timer?

    func start(_ view: ARSCNView) {
        self.view = view
        guard ARWorldTrackingConfiguration.isSupported else { status = "AR isn't available on this device"; return }
        let config = ARWorldTrackingConfiguration()
        config.planeDetection = [.horizontal]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { config.frameSemantics.insert(.sceneDepth) }
        view.session.run(config)
        timer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
    }
    func stop() { timer?.invalidate(); view?.session.pause() }

    private func poll() {
        if AVCaptureDevice.authorizationStatus(for: .video) == .denied { status = "Allow camera access in the Settings app"; return }
        hasTable = tablePoint() != nil
        status = hasTable ? "Table found. Fit the whole meal in view" : "Looking for the table. Move slowly"
    }

    /// Where the centre of the view meets the table. Prefers a detected plane: an estimated one can sit on top of the food.
    private func tablePoint() -> SIMD3<Float>? {
        guard let view, view.bounds.width > 0 else { return nil }
        let c = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        for target in [ARRaycastQuery.Target.existingPlaneGeometry, .existingPlaneInfinite, .estimatedPlane] {
            if let q = view.raycastQuery(from: c, allowing: target, alignment: .horizontal), let hit = view.session.raycast(q).first {
                let t = hit.worldTransform.columns.3
                return SIMD3(t.x, t.y, t.z)
            }
        }
        return nil
    }

    func capture() -> MealInput? {
        guard let frame = view?.session.currentFrame else { return nil }
        let ci = CIImage(cvPixelBuffer: frame.capturedImage).oriented(.right)
        guard let cg = CIContext().createCGImage(ci, from: ci.extent) else { return nil }
        let photo = UIImage(cgImage: cg)
        guard let table = tablePoint() else { return MealInput(image: photo) }

        let cam = frame.camera
        let offset = table - SIMD3(cam.transform.columns.3.x, cam.transform.columns.3.y, cam.transform.columns.3.z)
        let forward = -SIMD3(cam.transform.columns.2.x, cam.transform.columns.2.y, cam.transform.columns.2.z)
        let distance = simd_dot(offset, forward)
        guard distance > 0.1, distance < 2.5 else { return MealInput(image: photo) }
        let metersPerPixel = distance / cam.intrinsics[0][0]
        // The sensor is landscape; the photo is turned upright, so its width is the sensor's height.
        var scale = PhotoScale(distanceCm: Double(distance) * 100,
                               frameWidthCm: Double(metersPerPixel) * Double(cam.imageResolution.height) * 100,
                               frameHeightCm: Double(metersPerPixel) * Double(cam.imageResolution.width) * 100)
        if let depth = frame.sceneDepth?.depthMap, let grid = Self.grid(depth, camera: cam),
           let m = grid.aboveTable(camera: cam.transform, center: table) {
            scale.heightCm = m.heightCm; scale.volumeMl = m.volumeMl
        }
        return MealInput(image: Self.drawScaleBar(on: photo, pixelsPerCm: 0.01 / CGFloat(metersPerPixel)), scale: scale)
    }

    private static func grid(_ buffer: CVPixelBuffer, camera: ARCamera) -> DepthGrid? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_DepthFloat32, let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        var values: [Float] = []
        values.reserveCapacity(w * h)
        for y in 0..<h { values += UnsafeBufferPointer(start: (base + y * stride).assumingMemoryBound(to: Float.self), count: w) }
        let sx = Float(w) / Float(camera.imageResolution.width), sy = Float(h) / Float(camera.imageResolution.height)
        let k = camera.intrinsics
        return DepthGrid(width: w, height: h, depth: values, fx: k[0][0] * sx, fy: k[1][1] * sy, cx: k[2][0] * sx, cy: k[2][1] * sy)
    }

    private static func drawScaleBar(on image: UIImage, pixelsPerCm: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(at: .zero)
            let bar = CGRect(x: 40, y: image.size.height - 70, width: pixelsPerCm * 5, height: 14)
            UIColor.black.setFill(); UIRectFill(bar.insetBy(dx: -4, dy: -4))
            UIColor.white.setFill(); UIRectFill(bar)
            ("5 cm" as NSString).draw(at: CGPoint(x: bar.minX, y: bar.minY - 56),
                                      withAttributes: [.font: UIFont.boldSystemFont(ofSize: 42), .foregroundColor: UIColor.white, .strokeColor: UIColor.black, .strokeWidth: -4])
        }
    }
}

private struct MealARView: UIViewRepresentable {
    var model: MealCameraModel
    func makeUIView(context: Context) -> ARSCNView {
        let v = ARSCNView()
        model.start(v)
        return v
    }
    func updateUIView(_ v: ARSCNView, context: Context) {}
    static func dismantleUIView(_ v: ARSCNView, coordinator: Coordinator) { coordinator.model.stop() }
    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    @MainActor final class Coordinator { let model: MealCameraModel; init(model: MealCameraModel) { self.model = model } }
}
