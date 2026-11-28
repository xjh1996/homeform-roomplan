import ARKit
import CoreImage
import Foundation
import UIKit
import simd

private struct TransformsFrame: Encodable {
    let file_path: String
    let transform_matrix: [[Float]]
}

private struct TransformsDataset: Encodable {
    let fl_x: Double
    let fl_y: Double
    let cx: Double
    let cy: Double
    let w: Int
    let h: Int
    let camera_model: String
    let frames: [TransformsFrame]
}

final class KeyframeCollector {
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let encodeQueue = DispatchQueue(label: "com.homeform.keyframe-encoder", qos: .utility)

    private weak var arSession: ARSession?
    private var timer: Timer?
    private var stagingDir: URL?
    private var previousTickTransform: simd_float4x4?
    private var lastCapturedTransform: simd_float4x4?
    private var recordedFrames: [TransformsFrame] = []
    private var intrinsicsRef: (flX: Double, flY: Double, cx: Double, cy: Double, w: Int, h: Int)?
    private var onCountChange: ((Int) -> Void)?
    private var onKeyframeCaptured: ((simd_float4x4, simd_float3x3, CGSize) -> Void)?
    private let maxFrames = 110

    func start(
        session: ARSession,
        onCountChange: @escaping (Int) -> Void,
        onKeyframeCaptured: ((simd_float4x4, simd_float3x3, CGSize) -> Void)? = nil
    ) {
        stop()
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("homeform_frames_\(UUID().uuidString)", isDirectory: true)
        let imagesDir = tempDir.appendingPathComponent("images", isDirectory: true)
        try? FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)

        self.arSession = session
        self.stagingDir = tempDir
        self.previousTickTransform = nil
        self.lastCapturedTransform = nil
        self.recordedFrames = []
        self.intrinsicsRef = nil
        self.onCountChange = onCountChange
        self.onKeyframeCaptured = onKeyframeCaptured
        onCountChange(0)

        let t = Timer.scheduledTimer(withTimeInterval: 0.30, repeats: true) { [weak self] _ in
            self?.tick()
        }
        self.timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        arSession = nil
    }

    func saveDataset(to destinationFolder: URL) throws -> Int {
        encodeQueue.sync {}
        guard let stagingDir, !recordedFrames.isEmpty, let intrinsicsRef else {
            return 0
        }
        let imagesSrc = stagingDir.appendingPathComponent("images", isDirectory: true)
        let imagesDst = destinationFolder.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDst, withIntermediateDirectories: true)

        for frame in recordedFrames {
            let filename = URL(fileURLWithPath: frame.file_path).lastPathComponent
            let srcFile = imagesSrc.appendingPathComponent(filename)
            let dstFile = imagesDst.appendingPathComponent(filename)
            if FileManager.default.fileExists(atPath: srcFile.path) {
                if FileManager.default.fileExists(atPath: dstFile.path) {
                    try? FileManager.default.removeItem(at: dstFile)
                }
                try FileManager.default.copyItem(at: srcFile, to: dstFile)
            }
        }

        let dataset = TransformsDataset(
            fl_x: intrinsicsRef.flX,
            fl_y: intrinsicsRef.flY,
            cx: intrinsicsRef.cx,
            cy: intrinsicsRef.cy,
            w: intrinsicsRef.w,
            h: intrinsicsRef.h,
            camera_model: "OPENCV",
            frames: recordedFrames
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(dataset)
        try data.write(to: destinationFolder.appendingPathComponent("transforms.json"), options: .atomic)
        return recordedFrames.count
    }

    private func tick() {
        guard let session = arSession,
              let frame = session.currentFrame,
              let stagingDir else { return }

        let current = frame.camera.transform
        defer { previousTickTransform = current }

        if recordedFrames.count >= maxFrames { return }
        guard case .normal = frame.camera.trackingState else { return }

        // Motion-stability gate: skip frames during rapid wrist movement to avoid motion blur
        if let prevTick = previousTickTransform, isMovingTooFast(from: prevTick, to: current) {
            return
        }

        if let prevCap = lastCapturedTransform, !shouldCapture(from: prevCap, to: current) {
            return
        }
        lastCapturedTransform = current

        let index = recordedFrames.count
        let filename = String(format: "frame_%04d.jpg", index)
        let relPath = "images/\(filename)"
        let outURL = stagingDir.appendingPathComponent(relPath)

        let pixelBuffer = frame.capturedImage
        let origW = Double(CVPixelBufferGetWidth(pixelBuffer))
        let origH = Double(CVPixelBufferGetHeight(pixelBuffer))
        guard origW > 0, origH > 0 else { return }

        let scale = min(1.0, 1280.0 / origW)
        let targetW = max(1, Int((origW * scale).rounded()))
        let targetH = max(1, Int((origH * scale).rounded()))
        let sx = Double(targetW) / origW
        let sy = Double(targetH) / origH

        let intr = frame.camera.intrinsics
        if intrinsicsRef == nil {
            intrinsicsRef = (
                flX: Double(intr.columns.0.x) * sx,
                flY: Double(intr.columns.1.y) * sy,
                cx: Double(intr.columns.2.x) * sx,
                cy: Double(intr.columns.2.y) * sy,
                w: targetW,
                h: targetH
            )
        }

        let matrix: [[Float]] = [
            [current.columns.0.x, current.columns.1.x, current.columns.2.x, current.columns.3.x],
            [current.columns.0.y, current.columns.1.y, current.columns.2.y, current.columns.3.y],
            [current.columns.0.z, current.columns.1.z, current.columns.2.z, current.columns.3.z],
            [current.columns.0.w, current.columns.1.w, current.columns.2.w, current.columns.3.w]
        ]

        recordedFrames.append(TransformsFrame(file_path: relPath, transform_matrix: matrix))
        onCountChange?(recordedFrames.count)
        onKeyframeCaptured?(current, intr, CGSize(width: origW, height: origH))

        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            .transformed(by: CGAffineTransform(scaleX: CGFloat(sx), y: CGFloat(sy)))

        encodeQueue.async { [ciContext] in
            guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else { return }
            let uiImage = UIImage(cgImage: cgImage)
            if let jpeg = uiImage.jpegData(compressionQuality: 0.78) {
                try? jpeg.write(to: outURL, options: .atomic)
            }
        }
    }

    private func isMovingTooFast(from a: simd_float4x4, to b: simd_float4x4) -> Bool {
        let posA = simd_float3(a.columns.3.x, a.columns.3.y, a.columns.3.z)
        let posB = simd_float3(b.columns.3.x, b.columns.3.y, b.columns.3.z)
        if simd_distance(posA, posB) > 0.14 { return true }

        let fwdA = simd_normalize(simd_float3(-a.columns.2.x, -a.columns.2.y, -a.columns.2.z))
        let fwdB = simd_normalize(simd_float3(-b.columns.2.x, -b.columns.2.y, -b.columns.2.z))
        let dot = min(1.0, max(-1.0, simd_dot(fwdA, fwdB)))
        return acos(dot) > 0.18
    }

    private func shouldCapture(from a: simd_float4x4, to b: simd_float4x4) -> Bool {
        let posA = simd_float3(a.columns.3.x, a.columns.3.y, a.columns.3.z)
        let posB = simd_float3(b.columns.3.x, b.columns.3.y, b.columns.3.z)
        if simd_distance(posA, posB) >= 0.22 { return true }

        let fwdA = simd_normalize(simd_float3(-a.columns.2.x, -a.columns.2.y, -a.columns.2.z))
        let fwdB = simd_normalize(simd_float3(-b.columns.2.x, -b.columns.2.y, -b.columns.2.z))
        let dot = min(1.0, max(-1.0, simd_dot(fwdA, fwdB)))
        return acos(dot) >= 0.22
    }
}
