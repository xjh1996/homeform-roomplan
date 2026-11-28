import RealityKit
import SwiftUI

struct ARMeshContainer: UIViewRepresentable {
    let arView: ARView

    func makeUIView(context: Context) -> ARView {
        arView
    }

    func updateUIView(_ uiView: ARView, context: Context) {}
}

struct MeshScannerView: View {
    @EnvironmentObject private var store: ProjectStore
    @Environment(\.dismiss) private var dismiss
    @AppStorage("lanServerURL") private var lanServerURL = LanSyncService.defaultServerURL
    let homeName: String
    @State private var roomName: String
    @StateObject private var viewModel = MeshScannerViewModel()

    @State private var finishedStats: (vertices: Int, faces: Int)?
    @State private var savedProject: RoomProject?
    @State private var savedMeshURL: URL?
    @State private var savedFramesURL: URL?
    @State private var isSyncing = false
    @State private var syncStatusMessage: String?
    @State private var alertMessage: String?

    init(homeName: String, initialRoomName: String = "客厅") {
        self.homeName = homeName
        _roomName = State(initialValue: initialRoomName)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let stats = finishedStats {
                    resultView(stats)
                } else {
                    scanView
                }
            }
            .background(HomeStyle.background.ignoresSafeArea())
            .navigationTitle(finishedStats == nil ? "实景网格扫描" : "网格已采集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(finishedStats == nil ? "取消" : "完成") {
                        viewModel.stop()
                        dismiss()
                    }
                    .foregroundStyle(HomeStyle.deepGreen)
                }
            }
            .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("好", role: .cancel) { alertMessage = nil }
            } message: { Text(alertMessage ?? "") }
            .onAppear {
                if finishedStats == nil && !viewModel.isScanning {
                    viewModel.start()
                }
            }
            .onDisappear {
                if viewModel.isScanning {
                    viewModel.stop()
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
                    Text("\(homeName) · LiDAR 实体网格").font(.system(size: 12, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                    Text("绕家具与墙面缓慢移动，让彩色网格完整包住物体").font(.system(size: 11)).foregroundStyle(HomeStyle.muted)
                }
                Spacer()
                Image(systemName: "cube.transparent").foregroundStyle(HomeStyle.deepGreen)
                    .padding(10).background(HomeStyle.paleGreen, in: Circle())
            }
            .padding(.horizontal, 18).padding(.top, 8)

            ARMeshContainer(arView: viewModel.arView)
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("LiDAR · TEXTURED MESH", systemImage: "square.3.layers.3d")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        Text("已重建 \(viewModel.faceCount) 个三角面 · \(viewModel.capturedKeyframeCount) 张实景帧")
                            .font(.system(size: 11, weight: .medium))
                        Text("同步到电脑后将自动贴图生成游戏级 .glb 模型")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.8))
                    }
                    .foregroundStyle(.white).padding(12)
                    .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    .padding(12)
                }
                .overlay(alignment: .bottom) {
                    HStack(spacing: 7) {
                        Circle().fill(HomeStyle.green).frame(width: 7, height: 7)
                        Text("\(roomName) · 网格块 \(viewModel.anchorCount) · \(viewModel.capturedKeyframeCount) 帧")
                    }
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.54), in: Capsule()).padding(.bottom, 16)
                }
                .padding(.horizontal, 14)

            HStack(spacing: 12) {
                Button { viewModel.stop(); dismiss() } label: {
                    Text("取消").font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        .frame(maxWidth: .infinity).frame(height: 50).background(.white, in: RoundedRectangle(cornerRadius: 14))
                }
                Button(action: finishAndSave) {
                    Label("完成并导出网格", systemImage: "checkmark")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        .frame(maxWidth: .infinity).frame(height: 50).background(HomeStyle.green, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 12)
        }
    }

    private func resultView(_ stats: (vertices: Int, faces: Int)) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("LiDAR 实景网格已保存")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(HomeStyle.ink)
                    Text("顶点数：\(stats.vertices) · 三角面：\(stats.faces) · 实景照片：\(viewModel.capturedKeyframeCount) 张")
                        .font(.system(size: 12))
                        .foregroundStyle(HomeStyle.muted)
                    if let savedProject, let sizeText = store.formattedSize(for: savedProject) {
                        Text("本机数据大小：\(sizeText)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(HomeStyle.deepGreen)
                    }
                    Text("点击下方同步到电脑后，电脑会自动将实景照片投影到网格上，几秒内生成带贴图的 .glb 游戏模型。")
                        .font(.system(size: 11))
                        .foregroundStyle(HomeStyle.deepGreen)
                        .lineSpacing(3)
                }
                .padding(17)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))

                VStack(spacing: 12) {
                    Button(action: syncToComputer) {
                        HStack(spacing: 8) {
                            if isSyncing { ProgressView() } else { Image(systemName: "icloud.and.arrow.up") }
                            Text(isSyncing ? "正在同步并生成 GLB…" : "同步到电脑（自动生成 GLB 彩模）")
                        }
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        .frame(maxWidth: .infinity).frame(height: 50).background(HomeStyle.green, in: RoundedRectangle(cornerRadius: 14))
                    }
                    .disabled(isSyncing)

                    if let syncStatusMessage {
                        Text(syncStatusMessage)
                            .font(.system(size: 11))
                            .foregroundStyle(HomeStyle.deepGreen)
                    }

                    Button { dismiss() } label: {
                        Text("完成并返回")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                            .frame(maxWidth: .infinity).frame(height: 48).background(.white, in: RoundedRectangle(cornerRadius: 14))
                    }
                }
                .padding(17)
                .background(.white, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding(14)
        }
    }

    private func finishAndSave() {
        let baseID = UUID().uuidString
        let meshFilename = "lidar_mesh_\(baseID).ply"
        let framesFolder = "frames_\(baseID)"
        let meshURL = store.modelURL(meshFilename)
        let framesURL = store.modelURL(framesFolder)
        do {
            let stats = try viewModel.exportLidarMeshPLY(to: meshURL)
            viewModel.stop()
            let savedCount = (try? viewModel.keyframeCollector.saveDataset(to: framesURL)) ?? 0
            let trimmed = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
            let project = RoomProject(
                name: trimmed.isEmpty ? "未命名网格" : trimmed,
                homeName: homeName,
                areaSquareMeters: nil,
                modelFileName: nil,
                jsonFileName: nil,
                framesFolderName: savedCount > 0 ? framesFolder : nil,
                meshFileName: meshFilename
            )
            store.add(project)
            savedProject = project
            savedMeshURL = meshURL
            savedFramesURL = savedCount > 0 ? framesURL : nil
            finishedStats = stats
        } catch {
            alertMessage = "网格导出失败：\(error.localizedDescription)"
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
                    usdzURL: nil,
                    jsonURL: nil,
                    framesFolderURL: savedFramesURL,
                    meshURL: savedMeshURL
                )
                syncStatusMessage = "已同步并在电脑端生成 GLB 彩模：\(lanServerURL)"
            } catch {
                alertMessage = error.localizedDescription
            }
            isSyncing = false
        }
    }
}
