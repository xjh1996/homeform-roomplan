import QuickLook
import SwiftUI

struct ProjectsView: View {
    @EnvironmentObject private var store: ProjectStore
    @AppStorage("lanServerURL") private var lanServerURL = LanSyncService.defaultServerURL
    @State private var previewURL: URL?
    @State private var syncingRoomID: UUID?
    @State private var syncAlertMessage: String?

    var body: some View {
        List {
            if store.rooms.isEmpty {
                ContentUnavailableView("还没有扫描空间", systemImage: "cube.transparent", description: Text("完成第一次房间扫描后，模型会显示在这里。"))
                    .listRowBackground(Color.clear)
            }
            ForEach(store.rooms) { room in
                let usdzURL: URL? = {
                    guard let filename = room.modelFileName else { return nil }
                    let url = store.modelURL(filename)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }()
                let jsonURL: URL? = {
                    guard let filename = room.jsonFileName else { return nil }
                    let url = store.modelURL(filename)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }()
                let framesURL: URL? = {
                    guard let folder = room.framesFolderName else { return nil }
                    let url = store.modelURL(folder)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }()
                let meshURL: URL? = {
                    guard let filename = room.meshFileName else { return nil }
                    let url = store.modelURL(filename)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }()

                HStack(spacing: 10) {
                    Button {
                        if let usdzURL { previewURL = usdzURL }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "cube.transparent").foregroundStyle(HomeStyle.deepGreen)
                                .frame(width: 38, height: 38).background(HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(room.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                                Text("\(room.homeName) · \(room.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.system(size: 10)).foregroundStyle(HomeStyle.muted)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                if let area = room.areaSquareMeters {
                                    Text("\(area.formatted(.number.precision(.fractionLength(1)))) m²")
                                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(HomeStyle.muted)
                                }
                                if let sizeText = store.formattedSize(for: room) {
                                    Text(sizeText)
                                        .font(.system(size: 10, design: .monospaced)).foregroundStyle(HomeStyle.deepGreen)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if usdzURL != nil || jsonURL != nil || meshURL != nil {
                        Button {
                            syncRoom(room, usdzURL: usdzURL, jsonURL: jsonURL, framesURL: framesURL, meshURL: meshURL)
                        } label: {
                            if syncingRoomID == room.id {
                                ProgressView().frame(width: 31, height: 31)
                            } else {
                                Image(systemName: "icloud.and.arrow.up")
                                    .font(.system(size: 14, weight: .medium))
                                    .foregroundStyle(HomeStyle.deepGreen)
                                    .padding(8)
                                    .background(HomeStyle.paleGreen, in: Circle())
                            }
                        }
                        .buttonStyle(.borderless)
                        .disabled(syncingRoomID != nil)
                    }

                    if let usdzURL {
                        ShareLink(item: usdzURL) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(HomeStyle.deepGreen)
                                .padding(8)
                                .background(HomeStyle.paleGreen, in: Circle())
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .listRowBackground(Color.white)
            }
            .onDelete(perform: store.delete)
            if !store.rooms.isEmpty {
                Section {} footer: {
                    Text("本机模型与实景帧共占用：\(store.formattedTotalStorage())")
                        .font(.system(size: 11))
                        .foregroundStyle(HomeStyle.muted)
                }
            }
        }
        .scrollContentBackground(.hidden).background(HomeStyle.background)
        .navigationTitle("空间模型").navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($previewURL)
        .alert("电脑同步", isPresented: Binding(get: { syncAlertMessage != nil }, set: { if !$0 { syncAlertMessage = nil } })) {
            Button("好", role: .cancel) { syncAlertMessage = nil }
        } message: { Text(syncAlertMessage ?? "") }
    }

    private func syncRoom(_ room: RoomProject, usdzURL: URL?, jsonURL: URL?, framesURL: URL?, meshURL: URL?) {
        syncingRoomID = room.id
        Task {
            do {
                try await LanSyncService.upload(
                    serverBaseURL: lanServerURL,
                    room: room,
                    usdzURL: usdzURL,
                    jsonURL: jsonURL,
                    framesFolderURL: framesURL,
                    meshURL: meshURL
                )
                syncAlertMessage = "「\(room.name)」已同步到电脑工作台。"
            } catch {
                syncAlertMessage = error.localizedDescription
            }
            syncingRoomID = nil
        }
    }
}
