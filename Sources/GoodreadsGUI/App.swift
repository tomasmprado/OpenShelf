import SwiftUI

/// Lets `AppDelegate` (not a `View`, so it has no `@Environment`) reopen the
/// main window after it's been closed — `NSApp.windows` no longer contains it
/// at that point, so re-fronting an existing window isn't enough.
@MainActor
final class WindowManager {
    static let shared = WindowManager()
    var openMain: (() -> Void)?
    private init() { }
}

@main
struct GoodreadsGUIApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow

    init() {
        // `AsyncImage` (used everywhere here for covers and avatars) goes
        // through `URLSession.shared`, which respects `URLCache.shared` —
        // but that default cache is only 512KB memory / 10MB disk, tiny
        // next to a library's worth of cover art. A shelf pane recycling
        // rows while scrolling, or just switching panes and back, was
        // re-fetching covers that had already loaded once this session.
        URLCache.shared = URLCache(
            memoryCapacity: 64 * 1024 * 1024,
            diskCapacity: 256 * 1024 * 1024,
            directory: nil
        )
    }

    var body: some Scene {
        WindowGroup("OpenShelf", id: "main") {
            ContentView()
                .onAppear {
                    WindowManager.shared.openMain = {
                        // The window there is, not another one.
                        let open = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && ($0.isVisible || $0.isMiniaturized) }
                        if let open { open.makeKeyAndOrderFront(nil) } else { openWindow(id: "main") }
                    }
                }
                // goodreads-gui:// links go to the open window rather than a new one.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .onOpenURL { url in
                    guard url.scheme == ShareIntake.scheme else { return }
                    Task { await ShareIntake.handle(url) }
                }
        }
        .defaultSize(width: 820, height: 680)
        .commands {
            TextSizeCommands()
            PaneCommands()
            CommandGroup(replacing: .newItem) { }
            CommandGroup(after: .importExport) {
                Button("Reading Apps…") {
                    WindowManager.shared.openMain?()
                    LibraryModel.shared.activeSheet = .readingApps
                }
                Button("Sync Kobo…") {
                    WindowManager.shared.openMain?()
                    LibraryModel.shared.activeSheet = .koboSync
                }
                Button("Import Highlights…") {
                    WindowManager.shared.openMain?()
                    LibraryModel.shared.activeSheet = .importHighlights
                }
                Button("Photograph a Quote…") {
                    WindowManager.shared.openMain?()
                    LibraryModel.shared.activeSheet = .captureQuote
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Export to Markdown…") { Task { await LibraryModel.shared.exportMarkdown() } }
                Button("Scan a Barcode…") {
                    WindowManager.shared.openMain?()
                    LibraryModel.shared.activeSheet = .scanBarcode
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                Button("Scan Books at Home…") {
                    WindowManager.shared.openMain?()
                    LibraryModel.shared.activeSheet = .scanHome
                }
                Divider()
                Button("Back Up Notes & Progress…") {
                    Task {
                        if let status = await Backup.export() { LibraryModel.shared.status = status }
                    }
                }
                Button("Restore from Backup…") {
                    Task {
                        if let status = await Backup.restore() {
                            LibraryModel.shared.status = status
                            await LibraryModel.shared.reloadLocalData()
                        }
                    }
                }
            }
        }

        Settings {
            PreferencesView()
        }
    }
}

/// The Go menu: ⌘1–⌘6 for the panes, in the sidebar's order, and ⌘R.
private struct PaneCommands: Commands {
    var body: some Commands {
        CommandMenu("Go") {
            go("Home", .home, "1")
            go("Suggestions", .suggestions, "2")
            go("Friends", .friends, "3")
            go("Stats", .stats, "4")
            go("Notes", .quotes, "5")
            go("At Home", .atHome, "6")
            Divider()
            Button("Reload") { Task { await LibraryModel.shared.reloadPane() } }
                .keyboardShortcut("r", modifiers: .command)
        }
    }

    private func go(_ title: LocalizedStringKey, _ pane: LibraryModel.Pane, _ key: KeyEquivalent) -> some View {
        Button(title) {
            WindowManager.shared.openMain?()
            LibraryModel.shared.selection = pane
        }
        .keyboardShortcut(key, modifiers: .command)
    }
}
