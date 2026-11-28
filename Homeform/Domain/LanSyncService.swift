import Foundation

enum LanSyncError: LocalizedError {
    case invalidURL
    case missingFiles
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "电脑服务地址格式无效，请检查设置。"
        case .missingFiles:
            return "找不到可上传的模型文件。"
        case .serverError(let detail):
            return detail
        }
    }
}

enum LanSyncService {
    static let defaultServerURL = "http://192.168.5.2:8765"

    static func upload(serverBaseURL: String, room: RoomProject, usdzURL: URL?, jsonURL: URL?) async throws {
        let trimmed = serverBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmed)/api/upload"), url.scheme != nil, url.host != nil else {
            throw LanSyncError.invalidURL
        }

        let usdzData = usdzURL.flatMap { try? Data(contentsOf: $0) }
        let jsonData = jsonURL.flatMap { try? Data(contentsOf: $0) }
        guard usdzData != nil || jsonData != nil else {
            throw LanSyncError.missingFiles
        }

        let boundary = "HomeformBoundary-\(UUID().uuidString)"
        var body = Data()

        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        func appendFile(_ name: String, filename: String, mimeType: String, data: Data) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n".data(using: .utf8)!)
        }

        appendField("name", room.name)
        appendField("homeName", room.homeName)
        if let area = room.areaSquareMeters {
            appendField("areaSquareMeters", String(format: "%.2f", area))
        }
        if let usdzData {
            appendFile("usdz", filename: room.modelFileName ?? "model.usdz", mimeType: "model/vnd.usdz+zip", data: usdzData)
        }
        if let jsonData {
            appendFile("roomJson", filename: room.jsonFileName ?? "room.json", mimeType: "application/json", data: jsonData)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (responseData, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw LanSyncError.serverError("未收到有效的服务器响应。")
        }
        guard (200..<300).contains(http.statusCode) else {
            let msg = String(data: responseData, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw LanSyncError.serverError("同步失败（\(http.statusCode)）：\(msg)")
        }
    }
}
