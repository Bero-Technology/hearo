import AppKit
import SwiftUI

/// A window for choosing a character by looking at all of them.
///
/// The setting was a dropdown of names, which is exactly the wrong affordance: "Natori" and "Rice"
/// tell you nothing about which one you want on your desk, and the only way to find out was to pick
/// one, close the window, dictate, and look. Then repeat.
///
/// A grid, but not a grid of live models. Each Live2D character is a running WebGL context and
/// seven of them at once is a lot of machinery for a window open twenty seconds — so the cells show
/// a still, rendered once by the real renderer and kept, and the *selected* cell runs live. Motion
/// is part of the choice, but only for the one you are currently considering.
@MainActor
final class CharacterPicker: NSObject, NSWindowDelegate {
    static let shared = CharacterPicker()

    private var window: NSWindow?

    private override init() { super.init() }

    func show() {
        Live2DThumbnails.shared.ensure(Live2DView.installedModels())
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "选一个角色"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: CharacterPickerView())
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }

    func windowWillClose(_ notification: Notification) {
        // Dropped rather than hidden: the selected cell holds a WebGL context, and a picker nobody
        // has open should not still be rendering a character into an off-screen buffer.
        window = nil
    }
}

private struct CharacterPickerView: View {
    @ObservedObject private var store = ConfigStore.shared
    @ObservedObject private var installed = SidekickStore.shared
    @ObservedObject private var thumbs = Live2DThumbnails.shared
    @State private var showingStore = false

    private let cell = CGSize(width: 148, height: 190)

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: cell.width), spacing: 14)],
                    spacing: 14
                ) {
                    ForEach(CharacterCatalog.all()) { entry in
                        cellView(entry)
                    }
                }
                .padding(16)
            }
            Divider()
            footer
        }
        .frame(minWidth: 520, minHeight: 420)
        .sheet(isPresented: $showingStore) {
            Live2DStoreView(onClose: { showingStore = false })
        }
    }

    /// Rare things bottom-left behind a menu, the one ordinary action bottom-right, and the middle
    /// left empty unless something is actually happening.
    ///
    /// The first version put "检测颜色" next to "导入角色…" as equals. It is not one: it runs by
    /// itself, and giving it a button of its own tells people they might need to press it — which
    /// is untrue, and mildly alarming in the way that a "repair database" button is. The status
    /// line also swapped between a hint and a progress bar, which made the whole strip feel like it
    /// was moving underneath you.
    private var footer: some View {
        HStack(spacing: 10) {
            Menu {
                Button("重新检测颜色") { CharacterPalette.prepareAll() }
                Button("打开角色文件夹") { revealCharacterFolder() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 28)
            .help("不常用的东西")

            if thumbs.total > 0 {
                // Only while something is happening. Twenty silent seconds reads as a broken
                // window, but a permanent status line reads as clutter.
                ProgressView(value: Double(thumbs.total - thumbs.remaining), total: Double(thumbs.total))
                    .frame(width: 110)
                Text("正在准备 \(thumbs.total - thumbs.remaining)/\(thumbs.total)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else if !Live2DView.isAvailable {
                // The one hint worth keeping: without it, someone with no Live2D characters sees a
                // short grid and no reason why.
                Text("跑一次 ./Tools/fetch-live2d.sh 可以装上 Live2D 角色")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()
            // Two ways in, because they are genuinely different acts: one uses a file you already
            // have, the other goes and gets one. Hiding either behind the other makes somebody with
            // no characters at all hunt for the door.
            Button("从文件导入…") { importCharacter() }
            Button("从 Live2D 下载…") { showingStore = true }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// Show the characters in Finder rather than offering to delete them here.
    ///
    /// Removing a character is the obvious missing action, and deliberately not a button: these are
    /// files in someone's own directory, several of which they downloaded themselves, and an app
    /// that deletes them on one click is an app that will eventually delete the wrong one. Finder
    /// already does this well, with an undo.
    private func revealCharacterFolder() {
        let live2d = Live2DView.assets.appendingPathComponent("model", isDirectory: true)
        let kits = AppInfo.supportDir.appendingPathComponent("Sidekicks", isDirectory: true)
        let target = FileManager.default.fileExists(atPath: live2d.path) ? live2d : kits
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    /// Bring in a character from a folder or an archive.
    ///
    /// The official free models are not machine-downloadable — the links on Live2D's own pages are
    /// behind scripting, and a downloader built on guessed URLs is one that breaks silently the day
    /// they reorganise. So the app takes what you already have instead, which also covers everything
    /// bought or commissioned elsewhere. We should not be bundling other people's characters anyway;
    /// their licences are not ours to decide.
    private func importCharacter() {
        let panel = NSOpenPanel()
        panel.title = "选一个 Live2D 模型文件夹，或者一个角色包"
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let source = panel.url else { return }
        do {
            let name = try CharacterImport.install(from: source)
            L("imported character: \(name)")
            Live2DThumbnails.shared.ensure(Live2DView.installedModels())
            store.config.sidekick = name
        } catch {
            let alert = NSAlert()
            alert.messageText = "导入失败"
            // The reason, not just the fact. "Import failed" tells you to try again; telling you
            // there is no model3.json in there tells you what to look for.
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func cellView(_ entry: CharacterCatalog.Entry) -> some View {
        let chosen = entry.id == store.config.sidekick
        return Button {
            store.config.sidekick = entry.id
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    // Dark, because that is what the character sits on in the HUD. A white swatch
                    // flatters light art and hides the edges of dark art — the wrong way round for
                    // a decision being made here.
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(red: 0.13, green: 0.13, blue: 0.15))
                    portrait(entry, live: chosen)
                        .padding(6)
                }
                .frame(height: cell.height - 46)
                .overlay(alignment: .topTrailing) {
                    if chosen {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.white, .tint)
                            .padding(6)
                    }
                }

                VStack(spacing: 1) {
                    Text(entry.name).font(.system(size: 12, weight: .medium))
                    Text(entry.kind).font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(chosen ? Color.accentColor.opacity(0.16) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func portrait(_ entry: CharacterCatalog.Entry, live: Bool) -> some View {
        if let model = Builtin.live2dModel(of: entry.id) {
            if live {
                // One live context, and only for the character currently under consideration.
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    CharacterView(id: entry.id, levels: Self.levels(at: context.date),
                                  height: 160, width: 120, cropped: false)
                }
            } else if let image = thumbs.image(for: model) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                // Still being rendered. Saying so beats an empty square, which reads as a character
                // that failed to load rather than one that has not been drawn yet.
                VStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在生成").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
        } else {
            // Everything else is cheap enough to run live in every cell — a `Canvas` cat costs
            // nothing next to a WebGL context.
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                CharacterView(id: entry.id, levels: Self.levels(at: context.date),
                              height: 130, width: 120, cropped: false)
            }
        }
    }

    /// The same synthetic sentence the HUD preview uses: syllables inside an arc, then silence.
    /// A pure function of time, because mutating state from inside a `TimelineView` body is
    /// discarded and the character sits frozen at zero — which looks like a broken renderer.
    private static func levels(at date: Date) -> [CGFloat] {
        let now = date.timeIntervalSinceReferenceDate
        return (0..<Design.barCount).map { index in
            sample(at: now - Double(Design.barCount - 1 - index) * 0.05)
        }
    }

    private static func sample(at time: TimeInterval) -> CGFloat {
        let cycle = time.truncatingRemainder(dividingBy: 5.2)
        guard cycle < 4 else { return 0 }
        let p = cycle / 4
        let syllables = abs(sin(p * .pi * 9)) * abs(sin(p * .pi * 2.3))
        return CGFloat(min(1, syllables * (0.55 + 0.45 * sin(p * .pi))))
    }
}
