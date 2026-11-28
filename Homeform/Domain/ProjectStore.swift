import Foundation
import Combine

@MainActor
final class ProjectStore: ObservableObject {
    @Published private(set) var rooms: [RoomProject] = []
    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let folder = base.appendingPathComponent("Homeform", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appendingPathComponent("rooms.json")
        load()
    }

    func add(_ room: RoomProject) {
        rooms.insert(room, at: 0)
        save()
    }

    func delete(at offsets: IndexSet) {
        let removed = offsets.map { rooms[$0] }
        for index in offsets.sorted(by: >) { rooms.remove(at: index) }
        for room in removed {
            if let name = room.modelFileName { try? FileManager.default.removeItem(at: modelURL(name)) }
            if let jsonName = room.jsonFileName { try? FileManager.default.removeItem(at: modelURL(jsonName)) }
            if let framesName = room.framesFolderName { try? FileManager.default.removeItem(at: modelURL(framesName)) }
        }
        save()
    }

    func modelURL(_ name: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL), let saved = try? JSONDecoder().decode([RoomProject].self, from: data) else { return }
        rooms = saved.sorted { $0.createdAt > $1.createdAt }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(rooms) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
