import AppKit
import CoreSpotlight
import UserNotifications
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {


    func applicationDidFinishLaunching(_ notification: Notification) {
        AutoBackup.start()
        CloudSync.shared.start()
        ReadingAppsSync.shared.start()
        PriceWatch.start()
        MCPServer.shared.apply()
        Keychain.write("", for: "mcp-token")   // early builds kept the MCP token there
        // Suggestions and authors' countries get ready in the background,
        // window open or not.
        Task {
            try? await Task.sleep(for: .seconds(30))
            await LibraryModel.shared.buildRecommendations()
            await LibraryModel.shared.loadAuthorCountries(lookUp: true)
            await InfluenceAtlas.shared.load()
            while !Task.isCancelled {
                await LibraryModel.shared.fillQuietly()
                try? await Task.sleep(for: .seconds(12 * 3600))
                await LibraryModel.shared.buildRecommendations(force: true)
            }
        }
        LetterBox.shared.startDelivering()
        Task { await LibraryModel.shared.reloadLoans(); await LibraryModel.shared.reloadBorrowed(); await LibraryModel.shared.reloadOwned() }
        // The Soundtrack is gone: forget its Spotify sign-in and settings.
        Keychain.write("", for: "spotify-refresh-token")
        for key in ["spotifyClientID", "soundtrackEnergy"] { UserDefaults.standard.removeObject(forKey: key) }

        UNUserNotificationCenter.current().delegate = self
        ReadingReminder.registerCategory()
        ReadingReminder.reschedule()
    }

    /// The last changes get a moment to reach Goodreads; any that don't go on the next launch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !Outbox.shared.queue.isEmpty, Connectivity.shared.isOnline else { return .terminateNow }
        Task {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await LibraryModel.shared.sendOutbox() }
                group.addTask { try? await Task.sleep(for: .seconds(8)) }
                await group.next()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    // MARK: - Notifications

    /// Show notifications even while the app is in front.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let content = response.notification.request.content
        if let link = content.userInfo["url"] as? String, let url = URL(string: link) {
            await MainActor.run { _ = NSWorkspace.shared.open(url) }
            return
        }
        if content.categoryIdentifier == LetterBox.category {
            await MainActor.run {
                self.showLibrary()
                LibraryModel.shared.notesTab = .letters
                LibraryModel.shared.selection = .quotes
            }
            return
        }
        if content.categoryIdentifier == Loans.category {
            let bookID = content.userInfo["bookID"] as? String
            await MainActor.run {
                self.showLibrary()
                if let loan = bookID.flatMap({ LibraryModel.shared.borrowed[$0] ?? LibraryModel.shared.loans[$0] }) { LibraryModel.shared.showBookDetail(loan.asBook) }
            }
            return
        }
        if content.categoryIdentifier == KoboSync.category {
            let wantsSync = response.actionIdentifier == KoboSync.syncAction
                || response.actionIdentifier == UNNotificationDefaultActionIdentifier
            await MainActor.run {
                guard wantsSync else { return }
                self.showLibrary()
                LibraryModel.shared.activeSheet = .koboSync
            }
            return
        }
        guard content.categoryIdentifier == ReadingReminder.category,
              let entryID = content.userInfo["entryID"] as? String else { return }
        let typed = (response as? UNTextInputNotificationResponse)?.userText
        let opened = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        await MainActor.run {
            if opened { self.showLibrary() }
            ReadingReminder.handle(entryID: entryID, typed: typed)
        }
    }

    /// A book picked from Spotlight.
    func application(_ application: NSApplication,
                     continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
              let bookID = SpotlightIndex.bookID(fromIdentifier: identifier),
              let entry = ShelfCache.entry(bookID: bookID) else { return false }
        showLibrary()
        LibraryModel.shared.showBookDetail(entry.asBook)
        return true
    }

    @objc private func showLibrary() {
        NSApp.activate(ignoringOtherApps: true)
        // The SwiftUI scene owns the window; bring back whatever exists.
        for window in NSApp.windows where window.canBecomeMain {
            window.makeKeyAndOrderFront(nil)
            return
        }
        // Nothing to re-front — the window was closed, not just backgrounded.
        WindowManager.shared.openMain?()
    }
}
