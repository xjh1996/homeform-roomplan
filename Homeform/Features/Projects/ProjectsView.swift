import QuickLook
import SwiftUI

struct ProjectsView: View {
    @EnvironmentObject private var store: ProjectStore
    @State private var previewURL: URL?

    var body: some View {
        List {
            if store.rooms.isEmpty {
                ContentUnavailableView("还没有扫描空间", systemImage: "cube.transparent", description: Text("完成第一次房间扫描后，模型会显示在这里。"))
                    .listRowBackground(Color.clear)
            }
            ForEach(store.rooms) { room in
                let fileURL: URL? = {
                    guard let filename = room.modelFileName else { return nil }
                    let url = store.modelURL(filename)
                    return FileManager.default.fileExists(atPath: url.path) ? url : nil
                }()

                HStack(spacing: 12) {
                    Button {
                        if let fileURL { previewURL = fileURL }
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
                            if let area = room.areaSquareMeters {
                                Text("\(area.formatted(.number.precision(.fractionLength(1)))) m²")
                                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(HomeStyle.muted)
                            }
                        }
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if let fileURL {
                        ShareLink(item: fileURL) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .medium))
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
        }
        .scrollContentBackground(.hidden).background(HomeStyle.background)
        .navigationTitle("空间模型").navigationBarTitleDisplayMode(.inline)
        .quickLookPreview($previewURL)
    }
}
