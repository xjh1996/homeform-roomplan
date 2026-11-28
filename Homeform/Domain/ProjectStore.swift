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
            if let meshName = room.meshFileName { try? FileManager.default.removeItem(at: modelURL(meshName)) }
        }
        save()
    }

    func modelURL(_ name: String) -> URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
    }

    func storageBytes(for room: RoomProject) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for name in [room.modelFileName, room.jsonFileName, room.meshFileName].compactMap({ $0 }) {
            let url = modelURL(name)
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        if let folder = room.framesFolderName {
            let folderURL = modelURL(folder)
            if let enumerator = fm.enumerator(at: folderURL, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) {
                for case let fileURL as URL in enumerator {
                    if let vals = try? fileURL.resourceValues(forKeys: [.fileSizeKey]),
                       let size = vals.fileSize {
                        total += Int64(size)
                    }
                }
            }
        }
        return total
    }

    func formattedSize(for room: RoomProject) -> String? {
        let bytes = storageBytes(for: room)
        guard bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    func formattedTotalStorage() -> String {
        let total = rooms.reduce(Int64(0)) { $0 + storageBytes(for: $1) }
        return ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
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
