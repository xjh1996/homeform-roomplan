import QuickLook
import RoomPlan
import SwiftUI

struct ScannerFlowView: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lanServerURL") private var lanServerURL = LanSyncService.defaultServerURL
    let homeName: String
    @State private var roomName: String
    @StateObject private var viewModel = ScannerViewModel()
    @State private var alertMessage: String?
    @State private var showConfirmation = false
    @State private var savedProject: RoomProject?
    @State private var savedModelURL: URL?
    @State private var savedJsonURL: URL?
    @State private var savedFramesURL: URL?
    @State private var previewURL: URL?
    @State private var isSyncing = false
    @State private var syncStatusMessage: String?

    init(homeName: String, initialRoomName: String = "客厅") {
        self.homeName = homeName
        _roomName = State(initialValue: initialRoomName)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let capturedRoom = viewModel.capturedRoom {
                    resultView(capturedRoom)
                } else {
                    scanView
                }
            }
            .background(HomeStyle.background.ignoresSafeArea())
            .navigationTitle(viewModel.capturedRoom == nil ? "空间扫描" : "扫描结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(viewModel.capturedRoom == nil ? "取消" : "完成") {
                        if viewModel.isScanning { viewModel.cancel() }
                        dismiss()
                    }
                    .foregroundStyle(HomeStyle.deepGreen)
                }
            }
            .quickLookPreview($previewURL)
            .alert("扫描提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("好", role: .cancel) { alertMessage = nil }
            } message: { Text(alertMessage ?? "") }
            .alert("结束扫描？", isPresented: $showConfirmation) {
                Button("继续扫描", role: .cancel) { }
                Button("完成扫描", role: .destructive) { viewModel.stop() }
            } message: { Text("结束后将整理房间模型。尽量先环绕房间扫描一周。") }
            .onAppear {
                if viewModel.capturedRoom == nil && !viewModel.isScanning && !viewModel.isProcessing {
                    viewModel.start()
                }
            }
            .onDisappear {
                if viewModel.isScanning {
                    viewModel.cancel()
                }
            }
            .onChange(of: viewModel.errorMessage) { _, value in
                if let value { alertMessage = value }
            }
        }
    }

    private var scanView: some View {
        VStack(spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(homeName).font(.system(size: 12, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                    Text("慢慢环绕房间移动，尽量覆盖墙面和角落").font(.system(size: 11)).foregroundStyle(HomeStyle.muted)
                }
                Spacer()
                Image(systemName: "sensor.tag.radiowaves.forward").foregroundStyle(HomeStyle.deepGreen)
                    .padding(10).background(HomeStyle.paleGreen, in: Circle())
            }
            .padding(.horizontal, 18).padding(.top, 8)

            RoomCaptureContainer(captureView: viewModel.captureView)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("LiDAR · ROOMPLAN", systemImage: "viewfinder")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        Text(viewModel.trackingMessage).font(.system(size: 11))
                    }
                    .foregroundStyle(.white).padding(12)
                    .background(.black.opacity(0.42), in: RoundedRectangle(cornerRadius: 10)).padding(12)
                }
                .overlay(alignment: .bottom) {
                    HStack(spacing: 7) {
                        Circle().fill(HomeStyle.green).frame(width: 7, height: 7)
                        Text(viewModel.isProcessing ? "正在生成模型…" : "\(roomName) · 正在扫描 · 已采 \(viewModel.capturedKeyframeCount) 帧")
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.48), in: Capsule()).padding(.bottom, 16)
                }
                .padding(.horizontal, 14)
                .overlay {
                    if viewModel.isProcessing {
                        ProgressView("正在整理房间结构…")
                            .padding(22)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                    }
                }

            HStack(spacing: 12) {
                Label("空间结构", systemImage: "cube.transparent")
                Label("门窗识别", systemImage: "door.left.hand.open")
                Label("尺寸估算", systemImage: "ruler")
            }
            .font(.system(size: 10, weight: .medium)).foregroundStyle(HomeStyle.deepGreen)
            .padding(12).frame(maxWidth: .infinity).background(.white, in: RoundedRectangle(cornerRadius: 12)).padding(.horizontal, 14)

            HStack(spacing: 12) {
                Button { viewModel.cancel(); dismiss() } label: {
                    Text("取消").font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        .frame(maxWidth: .infinity).frame(height: 50).background(.white, in: RoundedRectangle(cornerRadius: 14))
                }
                Button { if viewModel.isScanning { showConfirmation = true } else { viewModel.start() } } label: {
                    Label(viewModel.isScanning ? "完成扫描" : "开始扫描", systemImage: viewModel.isScanning ? "checkmark" : "viewfinder")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        .frame(maxWidth: .infinity).frame(height: 50).background(HomeStyle.green, in: RoundedRectangle(cornerRadius: 14))
                }
                .disabled(viewModel.isProcessing)
            }.padding(.horizontal, 14).padding(.bottom, 12)
        }
    }

    private func resultView(_ room: CapturedRoom) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                RoomModelView(room: room)
                VStack(alignment: .leading, spacing: 12) {
                    Text("保存到空间库").font(.system(size: 14, weight: .bold, design: .rounded))
                    TextField("房间名称", text: $roomName).textFieldStyle(.roundedBorder)
                        .disabled(savedModelURL != nil)
                    Text("已识别 \(room.walls.count) 面墙、\(room.doors.count) 扇门、\(room.windows.count) 扇窗和 \(room.objects.count) 件物体（实景帧 \(viewModel.capturedKeyframeCount) 张）")
                        .font(.system(size: 11)).foregroundStyle(HomeStyle.muted)
                    Button(action: saveRoom) {
                        Label(savedModelURL == nil ? "保存房间并生成 USDZ" : "已保存到空间库",
                              systemImage: savedModelURL == nil ? "square.and.arrow.down" : "checkmark.circle.fill")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                            .frame(maxWidth: .infinity).frame(height: 50)
                            .background(savedModelURL == nil ? HomeStyle.green : HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(savedModelURL != nil)

                    if let savedModelURL {
                        Button(action: syncToComputer) {
                            HStack(spacing: 8) {
                                if isSyncing { ProgressView() } else { Image(systemName: "icloud.and.arrow.up") }
                                Text(isSyncing ? "正在同步到电脑…" : "同步到电脑 (3D 工作台)")
                            }
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                            .frame(maxWidth: .infinity).frame(height: 48).background(HomeStyle.green, in: RoundedRectangle(cornerRadius: 14))
                        }
                        .disabled(isSyncing)

                        if let syncStatusMessage {
                            Text(syncStatusMessage)
                                .font(.system(size: 11))
                                .foregroundStyle(HomeStyle.deepGreen)
                        }

                        Button { previewURL = savedModelURL } label: {
                            Label("Quick Look 预览 3D 模型", systemImage: "cube.transparent")
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.deepGreen)
                                .frame(maxWidth: .infinity).frame(height: 48).background(HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 14))
                        }
                        ShareLink(item: savedModelURL) {
                            Label("分享 USDZ 模型", systemImage: "square.and.arrow.up")
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.deepGreen)
                                .frame(maxWidth: .infinity).frame(height: 48).background(HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 14))
                        }
                        Button { dismiss() } label: {
                            Text("完成并返回")
                                .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                                .frame(maxWidth: .infinity).frame(height: 48).background(HomeStyle.background, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }
                .padding(17).background(.white, in: RoundedRectangle(cornerRadius: 16))
            }.padding(14)
        }
    }

    private func saveRoom() {
        guard savedModelURL == nil, let capturedRoom = viewModel.capturedRoom else { return }
        let baseID = UUID().uuidString
        let usdzFilename = "room_\(baseID).usdz"
        let jsonFilename = "room_\(baseID).json"
        let framesFolder = "frames_\(baseID)"
        let usdzURL = store.modelURL(usdzFilename)
        let jsonURL = store.modelURL(jsonFilename)
        let framesURL = store.modelURL(framesFolder)
        do {
            try capturedRoom.export(to: usdzURL, exportOptions: .parametric)
            let area = estimateArea(capturedRoom)
            let jsonData = try RoomExportEncoder.encode(capturedRoom, areaSquareMeters: area)
            try jsonData.write(to: jsonURL, options: .atomic)
            let savedCount = (try? viewModel.keyframeCollector.saveDataset(to: framesURL)) ?? 0
            let trimmedName = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
            let project = RoomProject(
                name: trimmedName.isEmpty ? "未命名房间" : trimmedName,
                homeName: homeName,
                areaSquareMeters: area,
                modelFileName: usdzFilename,
                jsonFileName: jsonFilename,
                framesFolderName: savedCount > 0 ? framesFolder : nil
            )
            store.add(project)
            savedProject = project
            savedModelURL = usdzURL
            savedJsonURL = jsonURL
            savedFramesURL = savedCount > 0 ? framesURL : nil
        } catch {
            alertMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    private func syncToComputer() {
        guard let savedProject, !isSyncing else { return }
        isSyncing = true
        syncStatusMessage = nil
        Task {
            do {
                try await LanSyncService.upload(
                    serverBaseURL: lanServerURL,
                    room: savedProject,
                    usdzURL: savedModelURL,
                    jsonURL: savedJsonURL,
                    framesFolderURL: savedFramesURL
                )
                syncStatusMessage = "已同步到电脑工作台：\(lanServerURL)"
            } catch {
                alertMessage = error.localizedDescription
            }
            isSyncing = false
        }
    }

    private func estimateArea(_ room: CapturedRoom) -> Double? {
        let areas = room.floors.map { floor -> Double in
            let dimensions = [Double(floor.dimensions.x), Double(floor.dimensions.y), Double(floor.dimensions.z)].sorted(by: >)
            return dimensions[0] * dimensions[1]
        }
        let area = areas.reduce(0, +)
        return area > 1 && area < 500 ? area : nil
    }
}
