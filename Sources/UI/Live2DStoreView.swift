import AppKit
import SwiftUI

/// The characters Live2D gives away, listed and downloadable in place.
///
/// I told the user this could not be done, having grepped the sample pages for `.zip` links and
/// found none. The links are built by `sample-data/js/download.js`, which is a plain table of
/// id → archive — so this reads their own list rather than guessing at addresses, and stays right
/// when they change it.
///
/// Licence, stated on screen rather than buried: individuals and businesses under ¥10M annual
/// revenue may use these freely, and the publication licence is only triggered by publishing.
struct Live2DStoreView: View {
    var onClose: () -> Void

    @State private var entries: [Live2DCatalog.Entry] = []
    @State private var loading = true
    @State private var failure: String?
    @State private var busy: Set<String> = []
    @State private var done: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Live2D 官方免费角色").font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("关闭") { onClose() }
            }
            .padding(12)
            Divider()

            if loading {
                ProgressView("正在取清单…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                // "There are none" and "we could not ask" need different words: the first sends you
                // looking for another source, the second sends you to check the network.
                VStack(spacing: 8) {
                    Text("取不到清单").font(.system(size: 13, weight: .medium))
                    Text(failure).font(.system(size: 11)).foregroundStyle(.secondary)
                    Button("再试一次") { Task { await load() } }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 12)], spacing: 12) {
                        ForEach(entries) { entry in cell(entry) }
                    }
                    .padding(12)
                }
            }

            Divider()
            HStack(spacing: 8) {
                Text("个人和年营收 1000 万日元以下的企业可以免费使用，发布协议只在你发布内容时才触发。")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                // nizima is Live2D's own marketplace and has no public API — models there are files
                // you download. That path already works: 从文件导入… takes them. So this is a link
                // out, not a store embedded in a store.
                Button("更多角色（nizima）") {
                    if let url = URL(string: "https://nizima.com/") { NSWorkspace.shared.open(url) }
                }
                .controlSize(.small)
            }
            .padding(10)
        }
        .frame(width: 520, height: 560)
        .task { await load() }
    }

    private func cell(_ entry: Live2DCatalog.Entry) -> some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.primary.opacity(0.06))
                if let preview = entry.preview {
                    // Live2D's own gallery picture. Loaded straight from their site rather than
                    // copied here: it is their artwork, and a cache of it is a copy we would have to
                    // keep in step with a page we do not control.
                    AsyncImage(url: preview) { phase in
                        switch phase {
                        case .success(let image):
                            image.resizable().aspectRatio(contentMode: .fill)
                        case .failure:
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        default:
                            ProgressView().controlSize(.small)
                        }
                    }
                } else {
                    // Three of the twenty-eight have no picture we could match with confidence.
                    // Showing nothing is the honest answer; showing a *nearby* character's picture
                    // would be a claim about what you are downloading.
                    Image(systemName: "person.crop.square")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 7))

            Text(entry.title).font(.system(size: 11)).lineLimit(1)

            if done.contains(entry.id) {
                Label("已装", systemImage: "checkmark").font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else if busy.contains(entry.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("下载") { Task { await download(entry) } }
                    .controlSize(.small)
            }
        }
    }

    private func load() async {
        loading = true
        failure = nil
        do {
            entries = try await Live2DCatalog.fetch()
            if entries.isEmpty { failure = "他们的清单格式变了，解析不出来。" }
        } catch {
            failure = error.localizedDescription
        }
        loading = false
    }

    private func download(_ entry: Live2DCatalog.Entry) async {
        busy.insert(entry.id)
        defer { busy.remove(entry.id) }
        do {
            let id = try await CharacterImport.download(entry)
            done.insert(entry.id)
            // One archive can hold several characters, so the whole set is re-scanned rather than
            // just the one whose id came back.
            Live2DThumbnails.shared.ensure(Live2DView.installedModels())
            ConfigStore.shared.config.sidekick = id
            L("downloaded \(entry.id) -> \(id)")
        } catch {
            let alert = NSAlert()
            alert.messageText = "下载失败"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
