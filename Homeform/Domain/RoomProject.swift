import Foundation

struct RoomProject: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var name: String
    var homeName: String
    var createdAt: Date = .now
    var areaSquareMeters: Double?
    var modelFileName: String?
    var jsonFileName: String? = nil
    var framesFolderName: String? = nil
    var meshFileName: String? = nil
    var status: Status = .complete

    enum Status: String, Codable { case complete, needsReview }
}
