import Foundation
import RoomPlan
import simd

struct ExportedRoomElement: Codable {
    let id: String
    let category: String
    let dimensions: [Float]
    let position: [Float]
    let transform: [Float]
}

struct ExportedRoomCounts: Codable {
    let walls: Int
    let doors: Int
    let windows: Int
    let openings: Int
    let floors: Int
    let objects: Int
}

struct ExportedRoomData: Codable {
    let version: Int
    let source: String
    let exportedAt: String
    let areaSquareMeters: Double?
    let counts: ExportedRoomCounts
    let walls: [ExportedRoomElement]
    let doors: [ExportedRoomElement]
    let windows: [ExportedRoomElement]
    let openings: [ExportedRoomElement]
    let floors: [ExportedRoomElement]
    let objects: [ExportedRoomElement]
}

enum RoomExportEncoder {
    static func encode(_ room: CapturedRoom, areaSquareMeters: Double?) throws -> Data {
        let payload = ExportedRoomData(
            version: 1,
            source: "ios_roomplan",
            exportedAt: ISO8601DateFormatter().string(from: .now),
            areaSquareMeters: areaSquareMeters,
            counts: ExportedRoomCounts(
                walls: room.walls.count,
                doors: room.doors.count,
                windows: room.windows.count,
                openings: room.openings.count,
                floors: room.floors.count,
                objects: room.objects.count
            ),
            walls: room.walls.map { encodeSurface($0, category: "Wall") },
            doors: room.doors.map { encodeSurface($0, category: "Door") },
            windows: room.windows.map { encodeSurface($0, category: "Window") },
            openings: room.openings.map { encodeSurface($0, category: "Opening") },
            floors: room.floors.map { encodeSurface($0, category: "Floor") },
            objects: room.objects.map(encodeObject)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }

    private static func encodeSurface(_ surface: CapturedRoom.Surface, category: String) -> ExportedRoomElement {
        let t = surface.transform
        return ExportedRoomElement(
            id: surface.identifier.uuidString,
            category: category,
            dimensions: [surface.dimensions.x, surface.dimensions.y, surface.dimensions.z],
            position: [t.columns.3.x, t.columns.3.y, t.columns.3.z],
            transform: flatten(t)
        )
    }

    private static func encodeObject(_ object: CapturedRoom.Object) -> ExportedRoomElement {
        let t = object.transform
        let rawCat = String(describing: object.category)
        let category = rawCat.prefix(1).uppercased() + rawCat.dropFirst()
        return ExportedRoomElement(
            id: object.identifier.uuidString,
            category: category,
            dimensions: [object.dimensions.x, object.dimensions.y, object.dimensions.z],
            position: [t.columns.3.x, t.columns.3.y, t.columns.3.z],
            transform: flatten(t)
        )
    }

    private static func flatten(_ m: simd_float4x4) -> [Float] {
        [
            m.columns.0.x, m.columns.0.y, m.columns.0.z, m.columns.0.w,
            m.columns.1.x, m.columns.1.y, m.columns.1.z, m.columns.1.w,
            m.columns.2.x, m.columns.2.y, m.columns.2.z, m.columns.2.w,
            m.columns.3.x, m.columns.3.y, m.columns.3.z, m.columns.3.w
        ]
    }
}
