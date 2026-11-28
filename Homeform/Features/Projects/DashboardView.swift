import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var store: ProjectStore
    @AppStorage("lanServerURL") private var lanServerURL = LanSyncService.defaultServerURL
    @State private var showNewScan = false
    @State private var showEditHomeName = false
    @State private var homeName = "我的家"

    private var totalArea: Double { store.rooms.compactMap(\.areaSquareMeters).reduce(0, +) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("SPATIAL STUDIO").font(.system(size: 10, weight: .medium, design: .monospaced)).tracking(1.5).foregroundStyle(HomeStyle.muted)
                            Text("你的空间，正在成形。").font(.system(size: 25, weight: .bold, design: .rounded)).tracking(-0.8).foregroundStyle(HomeStyle.ink)
                            Text("从一次扫描开始，把房间变成可测量的数字模型。").font(.system(size: 12)).foregroundStyle(HomeStyle.muted)
                        }
                        Spacer(minLength: 0)
                    }
                    Button { showNewScan = true } label: {
                        Label("开始新扫描", systemImage: "plus")
                            .font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                            .frame(maxWidth: .infinity).frame(height: 50).background(HomeStyle.green, in: RoundedRectangle(cornerRadius: 14))
                    }
                    HStack(spacing: 10) {
                        StatCard(title: "已建模空间", value: "\(store.rooms.count)", unit: "个房间", icon: "cube.transparent")
                        StatCard(title: "累计扫描面积", value: totalArea.formatted(.number.precision(.fractionLength(0))), unit: "m²", icon: "square.dashed")
                    }
                    Card {
                        HStack { SectionHeader(title: "最近空间", subtitle: "本机保存的房间模型"); Spacer(); NavigationLink("全部") { ProjectsView() }.font(.system(size: 12, weight: .semibold)).foregroundStyle(HomeStyle.deepGreen) }
                            .padding(16)
                        Divider().overlay(HomeStyle.line)
                        if store.rooms.isEmpty {
                            ContentUnavailableView("还没有扫描空间", systemImage: "viewfinder", description: Text("用 iPhone 16 Pro 扫描一个房间，模型会保存在这里。"))
                                .frame(maxWidth: .infinity).padding(.vertical, 15)
                        } else {
                            ForEach(store.rooms.prefix(4)) { room in RoomRow(room: room) }
                        }
                    }
                    Card {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: "sensor.tag.radiowaves.forward").font(.system(size: 17)).foregroundStyle(HomeStyle.deepGreen)
                                .frame(width: 38, height: 38).background(HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 11))
                            VStack(alignment: .leading, spacing: 5) {
                                Text("为 LiDAR 扫描做好准备").font(.system(size: 13, weight: .bold)).foregroundStyle(HomeStyle.ink)
                                Text("在光线充足的房间内缓慢移动，完整环绕空间，效果更好。扫描结果可保存并分享为 USDZ。")
                                    .font(.system(size: 11)).foregroundStyle(HomeStyle.muted).lineSpacing(3)
                            }
                        }.padding(16)
                    }
                }.padding(.horizontal, 18).padding(.top, 13).padding(.bottom, 28)
            }
            .background(HomeStyle.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    HStack(spacing: 8) {
                        Image(systemName: "cube.transparent").font(.system(size: 15, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                            .frame(width: 29, height: 29).background(HomeStyle.green, in: RoundedRectangle(cornerRadius: 9))
                        Text("homeform").font(.system(size: 16, weight: .heavy, design: .rounded)).foregroundStyle(HomeStyle.ink)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showEditHomeName = true } label: {
                        Image(systemName: "person.crop.circle").foregroundStyle(HomeStyle.deepGreen)
                    }
                }
            }
            .toolbar(.visible, for: .tabBar)
            .alert("项目与电脑同步设置", isPresented: $showEditHomeName) {
                TextField("项目名称（例如：我的家）", text: $homeName)
                TextField("电脑地址（http://192.168.5.2:8765）", text: $lanServerURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("确定") {}
            } message: {
                Text("当前电脑工作台：\(lanServerURL)")
            }
            .sheet(isPresented: $showNewScan) { NewScanSheet(homeName: homeName) }
        }
    }
}

private struct StatCard: View {
    let title: String; let value: String; let unit: String; let icon: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: icon).font(.system(size: 15)).foregroundStyle(HomeStyle.deepGreen)
                .frame(width: 31, height: 31).background(HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 9))
            Text(title).font(.system(size: 10)).foregroundStyle(HomeStyle.muted)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 24, weight: .bold, design: .rounded)).foregroundStyle(HomeStyle.ink)
                Text(unit).font(.system(size: 9, weight: .medium, design: .monospaced)).foregroundStyle(HomeStyle.muted)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(13).background(.white, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(HomeStyle.line, lineWidth: 1))
    }
}

struct RoomRow: View {
    @EnvironmentObject private var store: ProjectStore
    let room: RoomProject
    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: room.meshFileName != nil && room.modelFileName == nil ? "square.3.layers.3d.top.filled" : "square.3.layers.3d")
                .font(.system(size: 17)).foregroundStyle(HomeStyle.deepGreen)
                .frame(width: 42, height: 42).background(HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 4) {
                Text(room.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                Text("\(room.homeName) · \(room.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.system(size: 10)).foregroundStyle(HomeStyle.muted)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                if let area = room.areaSquareMeters {
                    Text("\(area.formatted(.number.precision(.fractionLength(1)))) m²")
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(HomeStyle.muted)
                }
                if let sizeText = store.formattedSize(for: room) {
                    Text(sizeText)
                        .font(.system(size: 9, design: .monospaced)).foregroundStyle(HomeStyle.deepGreen)
                }
            }
        }.padding(.horizontal, 15).padding(.vertical, 11)
    }
}

struct NewScanSheet: View {
    enum ScanMode: String, CaseIterable, Identifiable {
        case mesh = "实景网格 (LiDAR GLB)"
        case roomPlan = "户型结构 (RoomPlan)"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    let homeName: String
    @State private var roomName = "客厅"
    @State private var scanMode: ScanMode = .mesh
    @State private var startScanner = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("开始新的空间扫描").font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(HomeStyle.ink)
                    Text(scanMode == .mesh
                         ? "直接采集 LiDAR 真实三角网格 + 实拍照片，传到电脑秒出带贴图的游戏级 .glb 模型。"
                         : "识别墙体、门窗与家具布局，并同步采集彩色关键帧。")
                        .font(.system(size: 12)).foregroundStyle(HomeStyle.muted).lineSpacing(3)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("扫描模式").font(.system(size: 11, weight: .semibold)).foregroundStyle(HomeStyle.muted)
                    Picker("扫描模式", selection: $scanMode) {
                        ForEach(ScanMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text("项目").font(.system(size: 11, weight: .semibold)).foregroundStyle(HomeStyle.muted).padding(.top, 4)
                    Text(homeName).font(.system(size: 14, weight: .medium)).padding(13).frame(maxWidth: .infinity, alignment: .leading).background(.white, in: RoundedRectangle(cornerRadius: 12))
                    Text("房间名称").font(.system(size: 11, weight: .semibold)).foregroundStyle(HomeStyle.muted).padding(.top, 4)
                    TextField("例如：客厅", text: $roomName).padding(13).background(.white, in: RoundedRectangle(cornerRadius: 12))
                }
                VStack(alignment: .leading, spacing: 9) {
                    Label("支持 LiDAR 的 iPhone 或 iPad", systemImage: "sensor.tag.radiowaves.forward")
                    Label("光线充足，缓慢移动", systemImage: "lightbulb")
                    Label(scanMode == .mesh ? "绕家具与墙面扫描，实时彩色网格包住即可" : "围绕房间完整扫描一周", systemImage: "arrow.triangle.2.circlepath")
                }.font(.system(size: 12)).foregroundStyle(HomeStyle.deepGreen).padding(15).frame(maxWidth: .infinity, alignment: .leading).background(HomeStyle.paleGreen, in: RoundedRectangle(cornerRadius: 14))
                Spacer()
                Button { startScanner = true } label: {
                    Label("进入扫描", systemImage: "viewfinder").font(.system(size: 14, weight: .semibold)).foregroundStyle(HomeStyle.ink)
                        .frame(maxWidth: .infinity).frame(height: 52).background(HomeStyle.green, in: RoundedRectangle(cornerRadius: 14))
                }
            }.padding(20).background(HomeStyle.background.ignoresSafeArea())
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("关闭") { dismiss() }.foregroundStyle(HomeStyle.deepGreen) } }
                .fullScreenCover(isPresented: $startScanner) {
                    let trimmed = roomName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let resolvedName = trimmed.isEmpty ? "客厅" : trimmed
                    if scanMode == .mesh {
                        MeshScannerView(homeName: homeName, initialRoomName: resolvedName)
                    } else {
                        ScannerFlowView(homeName: homeName, initialRoomName: resolvedName)
                    }
                }
        }
        .presentationDetents([.large])
    }
}
