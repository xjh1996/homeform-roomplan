import ARKit
import CoreGraphics
import Foundation
import RoomPlan
import simd

enum CoverageLevel {
    case missing
    case partial
    case covered
}

struct WallSegmentCoverage: Identifiable {
    let id: String
    let startXZ: CGPoint
    let endXZ: CGPoint
    let worldCenter: simd_float3
    let level: CoverageLevel
    let hitCount: Int
}

struct ProjectedMissingMarker: Identifiable {
    let id: String
    let normX: CGFloat
    let normY: CGFloat
    let isPartial: Bool
}

struct LiveCoverageSnapshot {
    let segments: [WallSegmentCoverage]
    let cameraPosXZ: CGPoint?
    let cameraForwardXZ: CGPoint?
    let coveragePercent: Int
    let missingCount: Int
    let wallCount: Int
    let doorCount: Int
    let windowCount: Int
    let objectCount: Int
    let guidanceText: String?
    let projectedMissingMarkers: [ProjectedMissingMarker]

    static let empty = LiveCoverageSnapshot(
        segments: [],
        cameraPosXZ: nil,
        cameraForwardXZ: nil,
        coveragePercent: 0,
        missingCount: 0,
        wallCount: 0,
        doorCount: 0,
        windowCount: 0,
        objectCount: 0,
        guidanceText: nil,
        projectedMissingMarkers: []
    )
}

@MainActor
final class ScanCoverageTracker {
    private struct KeyframePose {
        let rx: simd_float3
        let ry: simd_float3
        let rz: simd_float3
        let pos: simd_float3
        let flX: Float
        let flY: Float
        let cx: Float
        let cy: Float
        let w: Float
        let h: Float
    }

    private var latestRoom: CapturedRoom?
    private var capturedPoses: [KeyframePose] = []

    func reset() {
        latestRoom = nil
        capturedPoses = []
    }

    func updateRoom(_ room: CapturedRoom) {
        latestRoom = room
    }

    func recordKeyframe(transform t: simd_float4x4, intrinsics k: simd_float3x3, imageSize: CGSize) {
        let pose = KeyframePose(
            rx: simd_float3(t.columns.0.x, t.columns.0.y, t.columns.0.z),
            ry: simd_float3(-t.columns.1.x, -t.columns.1.y, -t.columns.1.z),
            rz: simd_float3(-t.columns.2.x, -t.columns.2.y, -t.columns.2.z),
            pos: simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z),
            flX: k.columns.0.x,
            flY: k.columns.1.y,
            cx: k.columns.2.x,
            cy: k.columns.2.y,
            w: Float(imageSize.width),
            h: Float(imageSize.height)
        )
        capturedPoses.append(pose)
    }

    func snapshot(for frame: ARFrame?) -> LiveCoverageSnapshot {
        let camTransform = frame?.camera.transform
        let camPosXZ: CGPoint? = camTransform.map { CGPoint(x: CGFloat($0.columns.3.x), y: CGFloat($0.columns.3.z)) }
        let camFwdXZ: CGPoint? = camTransform.map { t in
            let fx = CGFloat(-t.columns.2.x)
            let fz = CGFloat(-t.columns.2.z)
            let len = hypot(fx, fz)
            return len > 0.001 ? CGPoint(x: fx / len, y: fz / len) : CGPoint(x: 0, y: -1)
        }

        guard let room = latestRoom, !room.walls.isEmpty else {
            return LiveCoverageSnapshot(
                segments: [],
                cameraPosXZ: camPosXZ,
                cameraForwardXZ: camFwdXZ,
                coveragePercent: 0,
                missingCount: 0,
                wallCount: latestRoom?.walls.count ?? 0,
                doorCount: latestRoom?.doors.count ?? 0,
                windowCount: latestRoom?.windows.count ?? 0,
                objectCount: latestRoom?.objects.count ?? 0,
                guidanceText: "缓慢环绕房间移动，等待识别墙体轮廓…",
                projectedMissingMarkers: []
            )
        }

        var segments: [WallSegmentCoverage] = []
        for wall in room.walls {
            let t = wall.transform
            let width = max(0.3, wall.dimensions.x)
            let segCount = max(1, Int(ceil(width / 0.6)))
            let segLen = width / Float(segCount)
            let xAxis = simd_float3(t.columns.0.x, t.columns.0.y, t.columns.0.z)
            let center = simd_float3(t.columns.3.x, t.columns.3.y, t.columns.3.z)

            for idx in 0..<segCount {
                let offsetStart = -0.5 * width + Float(idx) * segLen
                let offsetEnd = offsetStart + segLen
                let offsetMid = 0.5 * (offsetStart + offsetEnd)

                let pStart = center + xAxis * offsetStart
                let pEnd = center + xAxis * offsetEnd
                let pMid = center + xAxis * offsetMid

                let hits = countHits(worldPoint: pMid)
                let level: CoverageLevel
                if hits == 0 {
                    level = .missing
                } else if hits < 3 {
                    level = .partial
                } else {
                    level = .covered
                }

                segments.append(
                    WallSegmentCoverage(
                        id: "\(wall.identifier.uuidString)_\(idx)",
                        startXZ: CGPoint(x: CGFloat(pStart.x), y: CGFloat(pStart.z)),
                        endXZ: CGPoint(x: CGFloat(pEnd.x), y: CGFloat(pEnd.z)),
                        worldCenter: pMid,
                        level: level,
                        hitCount: hits
                    )
                )
            }
        }

        let coveredScore = segments.reduce(0.0) { acc, seg in
            switch seg.level {
            case .missing: return acc
            case .partial: return acc + 0.55
            case .covered: return acc + 1.0
            }
        }
        let pct = segments.isEmpty ? 0 : min(100, Int((coveredScore / Double(segments.count) * 100.0).rounded()))
        let missingSegments = segments.filter { $0.level == .missing }
        let underCoveredSegments = segments.filter { $0.level != .covered }

        let guidance = buildGuidance(
            pct: pct,
            missing: missingSegments,
            partialCount: underCoveredSegments.count - missingSegments.count,
            camTransform: camTransform
        )

        var markers: [ProjectedMissingMarker] = []
        if let camera = frame?.camera {
            let virtSize = CGSize(width: 1000, height: 1000)
            let camPos = simd_float3(camera.transform.columns.3.x, camera.transform.columns.3.y, camera.transform.columns.3.z)
            let camFwd = simd_normalize(simd_float3(-camera.transform.columns.2.x, -camera.transform.columns.2.y, -camera.transform.columns.2.z))

            let candidates = underCoveredSegments
                .sorted { a, b in
                    if a.level != b.level { return a.level == .missing }
                    return simd_distance_squared(a.worldCenter, camPos) < simd_distance_squared(b.worldCenter, camPos)
                }

            for seg in candidates {
                if markers.count >= 6 { break }
                let delta = seg.worldCenter - camPos
                let forwardDist = simd_dot(delta, camFwd)
                if forwardDist < 0.35 || forwardDist > 6.5 { continue }
                let pt = camera.projectPoint(seg.worldCenter, orientation: .portrait, viewportSize: virtSize)
                let nx = pt.x / virtSize.width
                let ny = pt.y / virtSize.height
                if nx >= 0.08 && nx <= 0.92 && ny >= 0.14 && ny <= 0.86 {
                    markers.append(ProjectedMissingMarker(id: seg.id, normX: nx, normY: ny, isPartial: seg.level == .partial))
                }
            }
        }

        return LiveCoverageSnapshot(
            segments: segments,
            cameraPosXZ: camPosXZ,
            cameraForwardXZ: camFwdXZ,
            coveragePercent: pct,
            missingCount: missingSegments.count,
            wallCount: room.walls.count,
            doorCount: room.doors.count,
            windowCount: room.windows.count,
            objectCount: room.objects.count,
            guidanceText: guidance,
            projectedMissingMarkers: markers
        )
    }

    private func countHits(worldPoint p: simd_float3) -> Int {
        var hits = 0
        for pose in capturedPoses {
            let d = p - pose.pos
            let zc = simd_dot(d, pose.rz)
            if zc <= 0.35 || zc > 5.5 { continue }
            let xc = simd_dot(d, pose.rx)
            let yc = simd_dot(d, pose.ry)
            let u = pose.flX * (xc / zc) + pose.cx
            let v = pose.flY * (yc / zc) + pose.cy
            let padX = pose.w * 0.05
            let padY = pose.h * 0.05
            if u >= padX && u <= pose.w - padX && v >= padY && v <= pose.h - padY {
                hits += 1
            }
        }
        return hits
    }

    private func buildGuidance(
        pct: Int,
        missing: [WallSegmentCoverage],
        partialCount: Int,
        camTransform: simd_float4x4?
    ) -> String {
        if missing.isEmpty && partialCount == 0 {
            return "彩色覆盖已充足（\(pct)%），可点击完成扫描"
        }
        guard let t = camTransform else {
            return "还有 \(missing.count) 处橙色缺彩墙面待扫描"
        }

        let targets = missing.isEmpty ? [] : missing
        guard let nearest = targets.min(by: {
            let a = simd_float2(Float($0.startXZ.x + $0.endXZ.x) * 0.5 - t.columns.3.x, Float($0.startXZ.y + $0.endXZ.y) * 0.5 - t.columns.3.z)
            let b = simd_float2(Float($1.startXZ.x + $1.endXZ.x) * 0.5 - t.columns.3.x, Float($1.startXZ.y + $1.endXZ.y) * 0.5 - t.columns.3.z)
            return simd_length_squared(a) < simd_length_squared(b)
        }) else {
            return pct >= 85 ? "覆盖良好（\(pct)%），可微调补拍黄色区域或完成" : "还有 \(partialCount) 处黄色区域待补足角度"
        }

        let tx = Float(nearest.startXZ.x + nearest.endXZ.x) * 0.5 - t.columns.3.x
        let tz = Float(nearest.startXZ.y + nearest.endXZ.y) * 0.5 - t.columns.3.z
        let toTarget = simd_normalize(simd_float2(tx, tz))
        let fwd = simd_normalize(simd_float2(-t.columns.2.x, -t.columns.2.z))
        // In portrait orientation, screen-right corresponds to landscape -Y (-columns.1)
        let screenRight = simd_normalize(simd_float2(-t.columns.1.x, -t.columns.1.z))

        let dotFwd = simd_dot(toTarget, fwd)
        let dotRight = simd_dot(toTarget, screenRight)

        if dotFwd < 0.25 {
            return dotRight < 0 ? "向左转身，补拍橙色缺彩墙面（\(missing.count) 处）" : "向右转身，补拍橙色缺彩墙面（\(missing.count) 处）"
        }
        if abs(dotRight) > 0.45 {
            return dotRight < 0 ? "略微向左移动镜头，对准橙色高亮区域" : "略微向右移动镜头，对准橙色高亮区域"
        }
        return "对准屏幕橙色「缺彩」区域，缓慢平移即可"
    }
}
