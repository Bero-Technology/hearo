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
                    VStack(spacing: 2) {
                        ForEach(entries) { entry in row(entry) }
                    }
                    .padding(8)
                }
            }

            Divider()
            Text("个人和年营收 1000 万日元以下的企业可以免费使用，发布协议只在你发布内容时才触发。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .padding(10)
        }
        .frame(width: 420, height: 480)
        .task { await load() }
    }

    private func row(_ entry: Live2DCatalog.Entry) -> some View {
        HStack {
            Text(entry.title).font(.system(size: 12))
            Spacer()
            if done.contains(entry.id) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
            } else if busy.contains(entry.id) {
                ProgressView().controlSize(.small)
            } else {
                Button("下载") { Task { await download(entry) } }
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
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
