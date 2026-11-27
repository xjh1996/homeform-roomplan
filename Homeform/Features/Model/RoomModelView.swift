import RoomPlan
import SwiftUI

struct RoomModelView: View {
    let room: CapturedRoom

    var body: some View {
        VStack(spacing: 0) {
            ModelCanvas(room: room).padding(18)
            Divider()
            HStack(spacing: 12) {
                Label("\(room.walls.count) 面墙", systemImage: "square.dashed")
                Label("\(room.doors.count) 扇门", systemImage: "door.left.hand.open")
                Label("\(room.windows.count) 扇窗", systemImage: "window.vertical.open")
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(HomeStyle.deepGreen)
            .padding(.vertical, 14)
        }
        .background(Color(hex: 0xF0F3EE))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

private struct ModelCanvas: View {
    let room: CapturedRoom

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0xE8EDE6))
            Canvas { context, size in
                let wallSegments = room.walls.map { wall -> (CGPoint, CGPoint) in
                    let p = wall.transform.columns.3
                    let xAxis = wall.transform.columns.0
                    let dx = CGFloat(xAxis.x)
                    let dz = CGFloat(xAxis.z)
                    let len = hypot(dx, dz)
                    let ux = len > 0.0001 ? dx / len : 1
                    let uz = len > 0.0001 ? dz / len : 0
                    let half = CGFloat(wall.dimensions.x) / 2
                    let cx = CGFloat(p.x)
                    let cz = CGFloat(p.z)
                    return (
                        CGPoint(x: cx - ux * half, y: cz - uz * half),
                        CGPoint(x: cx + ux * half, y: cz + uz * half)
                    )
                }

                let openingPoints = (room.doors + room.windows).map { opening -> CGPoint in
                    let p = opening.transform.columns.3
                    return CGPoint(x: CGFloat(p.x), y: CGFloat(p.z))
                }

                let allPoints = wallSegments.flatMap { [$0.0, $0.1] } + openingPoints
                guard let minX = allPoints.map(\.x).min(),
                      let maxX = allPoints.map(\.x).max(),
                      let minZ = allPoints.map(\.y).min(),
                      let maxZ = allPoints.map(\.y).max() else { return }

                let padding: CGFloat = 24
                let spanX = max(maxX - minX, 0.5)
                let spanZ = max(maxZ - minZ, 0.5)
                let availW = max(size.width - padding * 2, 1)
                let availH = max(size.height - padding * 2, 1)
                let scale = min(availW / spanX, availH / spanZ)
                let midX = (minX + maxX) / 2
                let midZ = (minZ + maxZ) / 2
                let center = CGPoint(x: size.width / 2, y: size.height / 2)

                func map(_ point: CGPoint) -> CGPoint {
                    CGPoint(x: center.x + (point.x - midX) * scale,
                            y: center.y + (point.y - midZ) * scale)
                }

                for (start, end) in wallSegments {
                    var path = Path()
                    path.move(to: map(start))
                    path.addLine(to: map(end))
                    context.stroke(path, with: .color(HomeStyle.deepGreen.opacity(0.85)),
                                   style: StrokeStyle(lineWidth: 5, lineCap: .round))
                }

                for pt in openingPoints {
                    let mapped = map(pt)
                    context.fill(Path(ellipseIn: CGRect(x: mapped.x - 4, y: mapped.y - 4, width: 8, height: 8)),
                                 with: .color(Color(hex: 0xD8875F)))
                }
            }
            VStack {
                HStack {
                    Text("ROOM PLAN").font(.system(size: 9, weight: .medium, design: .monospaced))
                    Spacer()
                }
                Spacer()
                HStack {
                    Spacer()
                    Image(systemName: "rotate.3d").font(.system(size: 12))
                    Text("USDZ 模型").font(.system(size: 10))
                }
            }
            .foregroundStyle(HomeStyle.deepGreen.opacity(0.65)).padding(14)
        }
        .frame(height: 270)
    }
}
