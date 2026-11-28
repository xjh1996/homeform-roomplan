import ARKit
import Combine
import Foundation
import RealityKit
import simd

@MainActor
final class MeshScannerViewModel: ObservableObject {
    @Published var isScanning = false
    @Published var anchorCount = 0
    @Published var vertexCount = 0
    @Published var faceCount = 0
    @Published var capturedKeyframeCount = 0
    @Published var errorMessage: String?

    let arView = ARView(frame: .zero)
    let keyframeCollector = KeyframeCollector()
    private var statsTimer: Timer?

    func start() {
        guard ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) ||
              ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) else {
            errorMessage = "此设备不支持 LiDAR 网格重建，请使用配备 LiDAR 的 iPhone 或 iPad。"
            return
        }

        let config = ARWorldTrackingConfiguration()
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.meshWithClassification) {
            config.sceneReconstruction = .meshWithClassification
        } else {
            config.sceneReconstruction = .mesh
        }
        config.planeDetection = [.horizontal, .vertical]

        arView.debugOptions.insert(.showSceneUnderstanding)
        arView.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        isScanning = true
        anchorCount = 0
        vertexCount = 0
        faceCount = 0
        capturedKeyframeCount = 0

        keyframeCollector.start(session: arView.session) { [weak self] count in
            self?.capturedKeyframeCount = count
        }

        statsTimer?.invalidate()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshMeshStats()
            }
        }
    }

    func stop() {
        isScanning = false
        statsTimer?.invalidate()
        statsTimer = nil
        keyframeCollector.stop()
        arView.session.pause()
    }

    private func refreshMeshStats() {
        guard let anchors = arView.session.currentFrame?.anchors.compactMap({ $0 as? ARMeshAnchor }) else { return }
        anchorCount = anchors.count
        var vTotal = 0
        var fTotal = 0
        for a in anchors {
            vTotal += a.geometry.vertices.count
            fTotal += a.geometry.faces.count
        }
        vertexCount = vTotal
        faceCount = fTotal
    }

    func exportLidarMeshPLY(to url: URL) throws -> (vertices: Int, faces: Int) {
        guard let anchors = arView.session.currentFrame?.anchors.compactMap({ $0 as? ARMeshAnchor }),
              !anchors.isEmpty else {
            throw NSError(domain: "HomeformMesh", code: 1, userInfo: [NSLocalizedDescriptionKey: "还没有采集到任何 LiDAR 网格，请先环绕房间移动扫描。"])
        }

        var vertexData = Data()
        var faceData = Data()
        var totalVertices = 0
        var totalFaces = 0

        for anchor in anchors {
            let geom = anchor.geometry
            let vSource = geom.vertices
            let nSource = geom.normals
            let fElem = geom.faces
            guard fElem.indexCountPerPrimitive == 3, vSource.count > 0, fElem.count > 0 else { continue }

            let baseIndex = Int32(totalVertices)
            let t = anchor.transform

            for i in 0..<vSource.count {
                let vPtr = vSource.buffer.contents().advanced(by: vSource.offset + i * vSource.stride)
                let lv = vPtr.assumingMemoryBound(to: SIMD3<Float>.self).pointee
                let wv4 = t * SIMD4<Float>(lv.x, lv.y, lv.z, 1.0)

                var wx = wv4.x
                var wy = wv4.y
                var wz = wv4.z

                var nx: Float = 0
                var ny: Float = 1
                var nz: Float = 0
                if i < nSource.count {
                    let nPtr = nSource.buffer.contents().advanced(by: nSource.offset + i * nSource.stride)
                    let ln = nPtr.assumingMemoryBound(to: SIMD3<Float>.self).pointee
                    let wn4 = t * SIMD4<Float>(ln.x, ln.y, ln.z, 0.0)
                    let wn = SIMD3<Float>(wn4.x, wn4.y, wn4.z)
                    let len = simd_length(wn)
                    if len > 1e-6 {
                        let unit = wn / len
                        nx = unit.x
                        ny = unit.y
                        nz = unit.z
                    }
                }

                vertexData.append(Data(bytes: &wx, count: 4))
                vertexData.append(Data(bytes: &wy, count: 4))
                vertexData.append(Data(bytes: &wz, count: 4))
                vertexData.append(Data(bytes: &nx, count: 4))
                vertexData.append(Data(bytes: &ny, count: 4))
                vertexData.append(Data(bytes: &nz, count: 4))
            }

            let rawFaces = fElem.buffer.contents()
            let bpi = fElem.bytesPerIndex
            for f in 0..<fElem.count {
                var countByte: UInt8 = 3
                faceData.append(&countByte, count: 1)
                for k in 0..<3 {
                    let idxOffset = (f * 3 + k) * bpi
                    let localIdx: Int32
                    if bpi == 2 {
                        localIdx = Int32(rawFaces.advanced(by: idxOffset).assumingMemoryBound(to: UInt16.self).pointee)
                    } else {
                        localIdx = Int32(rawFaces.advanced(by: idxOffset).assumingMemoryBound(to: UInt32.self).pointee)
                    }
                    var globalIdx = baseIndex + localIdx
                    faceData.append(Data(bytes: &globalIdx, count: 4))
                }
            }

            totalVertices += vSource.count
            totalFaces += fElem.count
        }

        let header = """
        ply
        format binary_little_endian 1.0
        element vertex \(totalVertices)
        property float x
        property float y
        property float z
        property float nx
        property float ny
        property float nz
        element face \(totalFaces)
        property list uchar int vertex_indices
        end_header\n
        """
        var fileData = Data(header.utf8)
        fileData.append(vertexData)
        fileData.append(faceData)
        try fileData.write(to: url, options: .atomic)
        return (totalVertices, totalFaces)
    }
}
