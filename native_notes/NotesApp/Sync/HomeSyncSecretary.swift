import UIKit

extension SecretarySyncEnvironment {
    /// アプリの同期につなぐ（頼めるのは送受信だけ。設定・アドレス・合言葉には触らない）。
    static let app = SecretarySyncEnvironment(
        isReady: { HomeSyncController.shared?.engine != nil },
        sync: { note in await HomeSyncController.shared?.syncNow(firstPDF: note, asked: true) },
        state: {
            guard let sync = HomeSyncController.shared else { return SecretarySyncState() }
            let books = await sync.pdfBackgrounds?.progress() ?? PDFBackgroundSyncBridge.Progress()
            let now = sync.snapshot
            return SecretarySyncState(
                books: books.total, onServer: books.onServer,
                waiting: books.waiting.map { .init(note: $0.note, bytes: $0.bytes, reason: $0.reason) },
                sending: books.sending, confirmed: books.confirmed,
                pendingNotes: now.pendingPushCount, stuckNotes: now.pushErrorCount, pendingSmall: now.pendingKvCount,
                incomingNotes: now.waitingNoteCount, lastSyncAt: now.lastSyncAt, failed: now.lastError != nil)
        })
}
