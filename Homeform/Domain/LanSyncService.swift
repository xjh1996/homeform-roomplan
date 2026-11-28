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

private struct UploadResponse: Decodable {
    let ok: Bool
    let id: String
}

enum LanSyncService {
    static let defaultServerURL = "http://192.168.5.2:8765"

    static func upload(
        serverBaseURL: String,
        room: RoomProject,
        usdzURL: URL?,
        jsonURL: URL?,
        framesFolderURL: URL? = nil,
        meshURL: URL? = nil
    ) async throws {
        let trimmed = serverBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let uploadURL = URL(string: "\(trimmed)/api/upload"),
              uploadURL.scheme != nil,
              uploadURL.host != nil else {
            throw LanSyncError.invalidURL
        }

        let usdzData = usdzURL.flatMap { try? Data(contentsOf: $0) }
        let jsonData = jsonURL.flatMap { try? Data(contentsOf: $0) }
        let meshData = meshURL.flatMap { try? Data(contentsOf: $0) }
        guard usdzData != nil || jsonData != nil || meshData != nil else {
            throw LanSyncError.missingFiles
        }

        let boundary = "HomeformBoundary-\(UUID().uuidString)"
        var body = Data()

        appendField(&body, boundary: boundary, name: "name", value: room.name)
        appendField(&body, boundary: boundary, name: "homeName", value: room.homeName)
        if let area = room.areaSquareMeters {
            appendField(&body, boundary: boundary, name: "areaSquareMeters", value: String(format: "%.2f", area))
        }
        if let usdzData {
            appendFile(&body, boundary: boundary, name: "usdz", filename: room.modelFileName ?? "model.usdz", mimeType: "model/vnd.usdz+zip", data: usdzData)
        }
        if let jsonData {
            appendFile(&body, boundary: boundary, name: "roomJson", filename: room.jsonFileName ?? "room.json", mimeType: "application/json", data: jsonData)
        }
        if let meshData {
            appendFile(&body, boundary: boundary, name: "mesh", filename: room.meshFileName ?? "lidar_mesh.ply", mimeType: "application/octet-stream", data: meshData)
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: uploadURL, timeoutInterval: 45)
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

        if let framesFolderURL,
           let parsed = try? JSONDecoder().decode(UploadResponse.self, from: responseData) {
            try await uploadFramesIfPresent(baseURL: trimmed, scanID: parsed.id, folderURL: framesFolderURL)
        }
    }

    private static func uploadFramesIfPresent(baseURL: String, scanID: String, folderURL: URL) async throws {
        let transformsURL = folderURL.appendingPathComponent("transforms.json")
        let imagesDir = folderURL.appendingPathComponent("images", isDirectory: true)
        guard let transformsData = try? Data(contentsOf: transformsURL),
              let imageURLs = try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: nil)
                .filter({ $0.pathExtension.lowercased() == "jpg" })
                .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }),
              !imageURLs.isEmpty,
              let endpoint = URL(string: "\(baseURL)/api/scans/\(scanID)/frames") else {
            return
        }

        let boundary = "HomeformFrames-\(UUID().uuidString)"
        var body = Data()
        appendFile(&body, boundary: boundary, name: "transformsJson", filename: "transforms.json", mimeType: "application/json", data: transformsData)
        for imgURL in imageURLs {
            if let imgData = try? Data(contentsOf: imgURL) {
                appendFile(&body, boundary: boundary, name: "frame", filename: imgURL.lastPathComponent, mimeType: "image/jpeg", data: imgData)
            }
        }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var request = URLRequest(url: endpoint, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let (respData, resp) = try await URLSession.shared.data(for: request)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let msg = String(data: respData, encoding: .utf8) ?? "未知错误"
            throw LanSyncError.serverError("实景帧上传失败：\(msg)")
        }
    }

    private static func appendField(_ body: inout Data, boundary: String, name: String, value: String) {
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
        body.append("\(value)\r\n".data(using: .utf8)!)
    }

    private static func appendFile(_ body: inout Data, boundary: String, name: String, filename: String, mimeType: String, data: Data) {
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType)\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n".data(using: .utf8)!)
    }
}
