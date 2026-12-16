import Foundation
#if canImport(BiliMacState)
import BiliMacState
#endif
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Persists and coordinates local recommendation memory (watch completion, exposure dwell,
/// explicit dislikes, and cursor continuity across refreshes and app launches).
@MainActor
final class FeedIntelligenceStore: ObservableObject {
    static let shared = FeedIntelligenceStore()

    /// Only incremented on discrete user/completion/sync transitions (never during scroll).
    @Published private(set) var revision = 0

    private var state: FeedIntelligenceState
    private let fileURL: URL
    private var saveTask: Task<Void, Never>?
    private var historySyncTask: Task<Void, Never>?
    private var lastHistorySync: Date?
    private var lifecycleTokens: [NSObjectProtocol] = []

    private var bypassing: Bool {
        Env.demo || ProcessInfo.processInfo.environment["BILIMAC_PERFBENCH"] != nil
    }

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("BiliMac", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appendingPathComponent("feed-intel.json")
        if let data = try? Data(contentsOf: fileURL),
           var loaded = try? JSONDecoder().decode(FeedIntelligenceState.self, from: data) {
            loaded.prune(now: Date().timeIntervalSince1970)
            state = loaded
        } else {
            state = FeedIntelligenceState()
        }

        let nc = NotificationCenter.default
        #if os(macOS)
        lifecycleTokens.append(nc.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushNow() }
        })
        #elseif os(iOS)
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushNow() }
        })
        lifecycleTokens.append(nc.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushNow() }
        })
        #endif
    }

    var summaryText: String {
        _ = revision
        let blockedCount = state.dislikedBVIDs.count + state.dislikedOwnerMids.count
        return Lf("已记录 %@ 条观看 · %@ 条曝光 · %@ 项不感兴趣屏蔽",
                  "\(state.watches.count)", "\(state.exposures.count)", "\(blockedCount)")
    }

    // MARK: - Filtering & Decisions

    func isCompletedCard(_ card: VideoCard) -> Bool {
        if let p = card.progress, p == -1 { return true }
        if let p = card.progress, let d = card.duration, d > 0,
           FeedIntelligenceState.isCompleted(progress: Double(p), duration: Double(d), reachedEnd: false) {
            return true
        }
        return state.watches[card.bvid]?.completed == true
    }

    func filterHomeCards(_ cards: [VideoCard]) -> (kept: [VideoCard], softFallback: [VideoCard]) {
        guard AppSettings.shared.smartFeedFilter, !bypassing else {
            return (cards, [])
        }
        let now = Date().timeIntervalSince1970
        let res = state.filterCards(cards, bvid: \.bvid, ownerMid: \.ownerMid, now: now)
        return (res.kept, res.softFallback)
    }

    // MARK: - Feed Batches & Exposures

    func beginFeedBatch() {
        guard !bypassing else { return }
        state.beginFeedBatch()
    }

    func recordExposure(bvid: String) {
        guard AppSettings.shared.smartFeedFilter, !bypassing, !bvid.isEmpty else { return }
        state.recordExposure(bvid: bvid, now: Date().timeIntervalSince1970)
        scheduleSave()
    }

    func recordExposures(bvids: [String]) {
        guard AppSettings.shared.smartFeedFilter, !bypassing, !bvids.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        for bvid in bvids where !bvid.isEmpty {
            state.recordExposure(bvid: bvid, now: now)
        }
        scheduleSave()
    }

    func recordClick(bvid: String) {
        guard !bypassing, !bvid.isEmpty else { return }
        state.recordClick(bvid: bvid, now: Date().timeIntervalSince1970)
        scheduleSave()
    }

    // MARK: - Watch History & Dislike

    func recordWatch(
        bvid: String,
        aid: Int?,
        ownerMid: Int?,
        progress: Double,
        duration: Double,
        realPlayed: Double,
        reachedEnd: Bool
    ) {
        guard !bypassing, !bvid.isEmpty else { return }
        let wasCompleted = state.watches[bvid]?.completed ?? false
        state.recordWatch(
            bvid: bvid,
            aid: aid,
            ownerMid: ownerMid,
            progress: progress,
            duration: duration,
            realPlayed: realPlayed,
            reachedEnd: reachedEnd,
            now: Date().timeIntervalSince1970
        )
        let nowCompleted = state.watches[bvid]?.completed ?? false
        if !wasCompleted && nowCompleted {
            revision += 1
        }
        scheduleSave()
    }

    func recordDislike(bvid: String, ownerMid: Int?, blockOwner: Bool) {
        guard !bypassing else { return }
        state.recordDislike(
            bvid: bvid,
            ownerMid: ownerMid,
            blockOwner: blockOwner,
            now: Date().timeIntervalSince1970
        )
        revision += 1
        scheduleSave()
    }

    func mergeRemoteHistory(_ cards: [VideoCard]) {
        guard !bypassing, !cards.isEmpty else { return }
        let beforeCompleted = Set(cards.filter { state.watches[$0.bvid]?.completed == true }.map(\.bvid))
        let tuples = cards.map { card in
            (
                bvid: card.bvid,
                aid: card.aid,
                ownerMid: card.ownerMid,
                progress: card.progress,
                duration: card.duration,
                viewedAt: card.viewedAt?.timeIntervalSince1970
            )
        }
        state.mergeRemoteHistory(tuples, now: Date().timeIntervalSince1970)
        let afterCompleted = cards.contains { !beforeCompleted.contains($0.bvid) && state.watches[$0.bvid]?.completed == true }
        if afterCompleted {
            revision += 1
        }
        scheduleSave()
    }

    func syncAccountHistoryIfNeeded(force: Bool = false) {
        guard CookieJar.shared["SESSDATA"] != nil, !bypassing else { return }
        if !force, let lastHistorySync, Date().timeIntervalSince(lastHistorySync) < 15 * 60 { return }
        guard historySyncTask == nil else { return }
        lastHistorySync = Date()
        historySyncTask = Task(priority: .utility) { [weak self] in
            defer { Task { @MainActor [weak self] in self?.historySyncTask = nil } }
            var maxID: Int? = nil
            var viewAt: Int? = nil
            var mergedAny = false
            for _ in 0..<8 {
                guard !Task.isCancelled else { return }
                guard let page = try? await BiliAPI.shared.history(max: maxID, viewAt: viewAt) else { break }
                if page.items.isEmpty { break }
                await MainActor.run {
                    self?.mergeRemoteHistory(page.items)
                }
                mergedAny = true
                guard let m = page.max, m > 0, let v = page.viewAt else { break }
                maxID = m
                viewAt = v
            }
            if mergedAny {
                await MainActor.run {
                    guard let self else { return }
                    self.state.prune(now: Date().timeIntervalSince1970)
                    self.revision += 1
                    self.scheduleSave()
                }
            }
        }
    }

    // MARK: - Cursor Continuity

    func appRefreshCursor() -> (idx: Int, flush: Int) {
        (state.cursors.appTopIdx, state.cursors.appFlushCount)
    }

    func recordAppBatch(maxIdx: Int?, isRefresh: Bool) {
        guard !bypassing else { return }
        state.recordAppBatch(maxIdx: maxIdx, isRefresh: isRefresh)
        scheduleSave()
    }

    func resetAppCursor() {
        guard !bypassing else { return }
        state.resetAppCursor()
        scheduleSave()
    }

    func nextWebParams() -> (freshIdx: Int, freshIdx1h: Int, brush: Int, lastShowlist: String?) {
        let params = state.nextWebParams(now: Date().timeIntervalSince1970)
        if !bypassing { scheduleSave() }
        return params
    }

    func recordWebShown(cards: [VideoCard]) {
        guard !bypassing else { return }
        let aids = cards.compactMap(\.aid)
        guard !aids.isEmpty else { return }
        state.recordWebShown(aids: aids)
        scheduleSave()
    }

    // MARK: - Reset & Persistence

    func resetFilters() {
        historySyncTask?.cancel()
        historySyncTask = nil
        lastHistorySync = nil
        state.resetLocalFilters()
        revision += 1
        flushNow()
    }

    func clearForLogout() {
        historySyncTask?.cancel()
        historySyncTask = nil
        lastHistorySync = nil
        state.resetAll()
        revision += 1
        flushNow()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.flushNow()
        }
    }

    func flushNow() {
        saveTask?.cancel()
        saveTask = nil
        guard !bypassing else { return }
        state.prune(now: Date().timeIntervalSince1970)
        let snapshot = state
        let url = fileURL
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
