import Foundation

/// A single reason inside bilibili's phone feed `three_point_v2` menu (`dislike` or `feedback`).
public struct FeedDislikeOption: Identifiable, Hashable, Codable, Sendable {
    public let id: Int
    public let name: String
    public let toast: String?
    public let isFeedback: Bool

    public init(id: Int, name: String, toast: String? = nil, isFeedback: Bool = false) {
        self.id = id
        self.name = name
        self.toast = toast
        self.isFeedback = isFeedback
    }

    /// True when choosing this option also means blocking the creator locally (`UP主:...`).
    public var blocksOwner: Bool {
        !isFeedback && (id == 4 || name.hasPrefix("UP主"))
    }
}

/// Recommendation metadata attached to cards from the phone feed for negative feedback & tracking.
public struct FeedCardMeta: Hashable, Codable, Sendable {
    public var goto: String
    public var param: String
    public var idx: Int?
    public var trackID: String?
    public var rid: Int?
    public var tid: Int?
    public var dislikeOptions: [FeedDislikeOption]
    public var feedbackOptions: [FeedDislikeOption]

    public init(
        goto: String = "av",
        param: String,
        idx: Int? = nil,
        trackID: String? = nil,
        rid: Int? = nil,
        tid: Int? = nil,
        dislikeOptions: [FeedDislikeOption] = [],
        feedbackOptions: [FeedDislikeOption] = []
    ) {
        self.goto = goto
        self.param = param
        self.idx = idx
        self.trackID = trackID
        self.rid = rid
        self.tid = tid
        self.dislikeOptions = dislikeOptions
        self.feedbackOptions = feedbackOptions
    }
}

public struct WatchRecord: Codable, Equatable, Sendable {
    public var bvid: String
    public var aid: Int?
    public var ownerMid: Int?
    public var progress: Double
    public var duration: Double
    public var realPlayed: Double
    public var completed: Bool
    public var updatedAt: TimeInterval
    public var fromRemoteHistory: Bool

    public init(
        bvid: String,
        aid: Int? = nil,
        ownerMid: Int? = nil,
        progress: Double,
        duration: Double,
        realPlayed: Double,
        completed: Bool,
        updatedAt: TimeInterval,
        fromRemoteHistory: Bool = false
    ) {
        self.bvid = bvid
        self.aid = aid
        self.ownerMid = ownerMid
        self.progress = progress
        self.duration = duration
        self.realPlayed = realPlayed
        self.completed = completed
        self.updatedAt = updatedAt
        self.fromRemoteHistory = fromRemoteHistory
    }
}

public struct ExposureRecord: Codable, Equatable, Sendable {
    public var count: Int
    public var lastBatchID: Int
    public var firstSeenAt: TimeInterval
    public var lastSeenAt: TimeInterval
    public var clicked: Bool

    public init(
        count: Int,
        lastBatchID: Int,
        firstSeenAt: TimeInterval,
        lastSeenAt: TimeInterval,
        clicked: Bool = false
    ) {
        self.count = count
        self.lastBatchID = lastBatchID
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.clicked = clicked
    }
}

public struct FeedCursorState: Codable, Equatable, Sendable {
    public var appTopIdx: Int = 0
    public var appFlushCount: Int = 0
    public var webFreshIdx: Int = 0
    public var webFreshIdx1h: Int = 0
    public var webFresh1hStartedAt: TimeInterval = 0
    public var webBrush: Int = 0
    public var webLastShowlist: [String] = []

    public init(
        appTopIdx: Int = 0,
        appFlushCount: Int = 0,
        webFreshIdx: Int = 0,
        webFreshIdx1h: Int = 0,
        webFresh1hStartedAt: TimeInterval = 0,
        webBrush: Int = 0,
        webLastShowlist: [String] = []
    ) {
        self.appTopIdx = appTopIdx
        self.appFlushCount = appFlushCount
        self.webFreshIdx = webFreshIdx
        self.webFreshIdx1h = webFreshIdx1h
        self.webFresh1hStartedAt = webFresh1hStartedAt
        self.webBrush = webBrush
        self.webLastShowlist = webLastShowlist
    }
}

public enum FeedFilterDecision: Equatable, Sendable {
    case keep
    case softDrop
    case hardDrop
}

/// Pure, Codable state & policy engine for recommendation deduplication, watch completion,
/// dwell exposure decay, and pagination cursor continuity.
public struct FeedIntelligenceState: Codable, Equatable, Sendable {
    public static let defaultExposureThreshold = 3
    public static let defaultExposureCooldown: TimeInterval = 14 * 86_400
    public static let defaultDislikeTTL: TimeInterval = 180 * 86_400

    public var watches: [String: WatchRecord] = [:]
    public var exposures: [String: ExposureRecord] = [:]
    public var dislikedBVIDs: [String: TimeInterval] = [:]
    public var dislikedOwnerMids: [Int: TimeInterval] = [:]
    public var cursors = FeedCursorState()
    public var currentBatchID: Int = 1

    public init(
        watches: [String: WatchRecord] = [:],
        exposures: [String: ExposureRecord] = [:],
        dislikedBVIDs: [String: TimeInterval] = [:],
        dislikedOwnerMids: [Int: TimeInterval] = [:],
        cursors: FeedCursorState = FeedCursorState(),
        currentBatchID: Int = 1
    ) {
        self.watches = watches
        self.exposures = exposures
        self.dislikedBVIDs = dislikedBVIDs
        self.dislikedOwnerMids = dislikedOwnerMids
        self.cursors = cursors
        self.currentBatchID = currentBatchID
    }

    /// True once playback finished or reached the final credits/outro window.
    public static func isCompleted(progress: Double, duration: Double, reachedEnd: Bool) -> Bool {
        if reachedEnd || progress < 0 { return true }
        guard duration > 0 else { return false }
        if progress >= duration - 3 { return true }
        return duration >= 30 && (progress / duration) >= 0.92
    }

    /// Prevents instant bounces (< 30s on normal videos) from promoting related videos to the top of web feeds.
    public static func shouldPromoteRelated(realPlayed: Double, progress: Double, duration: Double, completed: Bool) -> Bool {
        if completed || realPlayed >= 30 { return true }
        if duration > 0, duration < 90, realPlayed >= max(10, duration * 0.35) { return true }
        return false
    }

    public mutating func beginFeedBatch() {
        currentBatchID = max(1, currentBatchID + 1)
    }

    public mutating func recordExposure(bvid: String, now: TimeInterval) {
        guard !bvid.isEmpty else { return }
        if var existing = exposures[bvid] {
            guard existing.lastBatchID != currentBatchID else {
                existing.lastSeenAt = max(existing.lastSeenAt, now)
                exposures[bvid] = existing
                return
            }
            if !existing.clicked, existing.count >= Self.defaultExposureThreshold,
               (now - existing.lastSeenAt) >= Self.defaultExposureCooldown {
                existing.count = 1
                existing.firstSeenAt = now
            } else {
                existing.count += 1
            }
            existing.lastBatchID = currentBatchID
            existing.lastSeenAt = max(existing.lastSeenAt, now)
            exposures[bvid] = existing
        } else {
            exposures[bvid] = ExposureRecord(
                count: 1,
                lastBatchID: currentBatchID,
                firstSeenAt: now,
                lastSeenAt: now,
                clicked: false
            )
        }
    }

    public mutating func recordClick(bvid: String, now: TimeInterval) {
        guard !bvid.isEmpty else { return }
        if var existing = exposures[bvid] {
            existing.clicked = true
            existing.lastSeenAt = max(existing.lastSeenAt, now)
            exposures[bvid] = existing
        } else {
            exposures[bvid] = ExposureRecord(
                count: 1,
                lastBatchID: currentBatchID,
                firstSeenAt: now,
                lastSeenAt: now,
                clicked: true
            )
        }
    }

    public mutating func recordWatch(
        bvid: String,
        aid: Int?,
        ownerMid: Int?,
        progress: Double,
        duration: Double,
        realPlayed: Double,
        reachedEnd: Bool,
        now: TimeInterval
    ) {
        guard !bvid.isEmpty else { return }
        // Ignore pure buffering/open noise where neither meaningful playback time nor completion occurred.
        if !reachedEnd && progress >= 0 && progress < 2 && realPlayed < 2 {
            return
        }
        let nowCompleted = Self.isCompleted(progress: progress, duration: duration, reachedEnd: reachedEnd)
        let existing = watches[bvid]
        let completed = (existing?.completed ?? false) || nowCompleted
        let effectiveProgress = completed ? -1 : progress
        watches[bvid] = WatchRecord(
            bvid: bvid,
            aid: aid ?? existing?.aid,
            ownerMid: ownerMid ?? existing?.ownerMid,
            progress: effectiveProgress,
            duration: duration > 0 ? duration : (existing?.duration ?? 0),
            realPlayed: max(existing?.realPlayed ?? 0, realPlayed),
            completed: completed,
            updatedAt: max(existing?.updatedAt ?? 0, now),
            fromRemoteHistory: false
        )
    }

    public mutating func mergeRemoteHistory(
        _ items: [(bvid: String, aid: Int?, ownerMid: Int?, progress: Int?, duration: Int?, viewedAt: TimeInterval?)],
        now: TimeInterval
    ) {
        for item in items {
            guard !item.bvid.isEmpty else { continue }
            guard let rawProgress = item.progress, rawProgress == -1 || rawProgress > 0 else { continue }
            let dur = Double(item.duration ?? 0)
            let prog = Double(rawProgress)
            let remoteCompleted = Self.isCompleted(progress: prog, duration: dur, reachedEnd: rawProgress == -1)
            let stamp = item.viewedAt ?? now

            if let existing = watches[item.bvid] {
                let completed = existing.completed || remoteCompleted
                let preferRemoteProgress = !existing.completed && stamp > existing.updatedAt
                let nextProgress: Double
                if completed {
                    nextProgress = -1
                } else if preferRemoteProgress {
                    nextProgress = prog
                } else {
                    nextProgress = existing.progress
                }
                let impliedPlayed = remoteCompleted ? dur : max(0, prog)
                watches[item.bvid] = WatchRecord(
                    bvid: item.bvid,
                    aid: item.aid ?? existing.aid,
                    ownerMid: item.ownerMid ?? existing.ownerMid,
                    progress: nextProgress,
                    duration: max(existing.duration, dur),
                    realPlayed: max(existing.realPlayed, impliedPlayed),
                    completed: completed,
                    updatedAt: max(existing.updatedAt, stamp),
                    fromRemoteHistory: existing.fromRemoteHistory && stamp >= existing.updatedAt
                )
            } else {
                watches[item.bvid] = WatchRecord(
                    bvid: item.bvid,
                    aid: item.aid,
                    ownerMid: item.ownerMid,
                    progress: remoteCompleted ? -1 : prog,
                    duration: dur,
                    realPlayed: remoteCompleted ? dur : max(0, prog),
                    completed: remoteCompleted,
                    updatedAt: stamp,
                    fromRemoteHistory: true
                )
            }
        }
    }

    public mutating func recordDislike(bvid: String, ownerMid: Int?, blockOwner: Bool, now: TimeInterval) {
        if !bvid.isEmpty {
            dislikedBVIDs[bvid] = now
        }
        if blockOwner, let mid = ownerMid, mid > 0 {
            dislikedOwnerMids[mid] = now
        }
    }

    public func evaluate(
        bvid: String,
        ownerMid: Int?,
        now: TimeInterval,
        exposureThreshold: Int = FeedIntelligenceState.defaultExposureThreshold,
        exposureCooldown: TimeInterval = FeedIntelligenceState.defaultExposureCooldown,
        dislikeTTL: TimeInterval = FeedIntelligenceState.defaultDislikeTTL
    ) -> FeedFilterDecision {
        if let ts = dislikedBVIDs[bvid], (now - ts) < dislikeTTL {
            return .hardDrop
        }
        if let mid = ownerMid, mid > 0, let ts = dislikedOwnerMids[mid], (now - ts) < dislikeTTL {
            return .hardDrop
        }
        if watches[bvid]?.completed == true {
            return .hardDrop
        }
        if watches[bvid] != nil {
            return .softDrop
        }
        if let exp = exposures[bvid],
           !exp.clicked,
           exp.count >= exposureThreshold,
           (now - exp.lastSeenAt) < exposureCooldown {
            return .softDrop
        }
        return .keep
    }

    public func filterCards<T>(
        _ cards: [T],
        bvid: (T) -> String,
        ownerMid: (T) -> Int?,
        now: TimeInterval
    ) -> (kept: [T], softFallback: [T], hardDropped: Int, softDropped: Int) {
        var kept: [T] = []
        var softFallback: [T] = []
        var hardDropped = 0
        var softDropped = 0
        kept.reserveCapacity(cards.count)
        for card in cards {
            switch evaluate(bvid: bvid(card), ownerMid: ownerMid(card), now: now) {
            case .keep:
                kept.append(card)
            case .softDrop:
                softDropped += 1
                softFallback.append(card)
            case .hardDrop:
                hardDropped += 1
            }
        }
        return (kept, softFallback, hardDropped, softDropped)
    }

    public mutating func nextWebParams(now: TimeInterval) -> (freshIdx: Int, freshIdx1h: Int, brush: Int, lastShowlist: String?) {
        if cursors.webFresh1hStartedAt == 0 || (now - cursors.webFresh1hStartedAt) >= 3600 {
            cursors.webFreshIdx1h = 0
            cursors.webFresh1hStartedAt = now
        }
        cursors.webFreshIdx += 1
        cursors.webFreshIdx1h += 1
        cursors.webBrush += 1
        let showlist = cursors.webLastShowlist.isEmpty ? nil : cursors.webLastShowlist.suffix(24).joined(separator: ",")
        return (cursors.webFreshIdx, cursors.webFreshIdx1h, cursors.webBrush, showlist)
    }

    public mutating func recordWebShown(aids: [Int]) {
        guard !aids.isEmpty else { return }
        var combined = cursors.webLastShowlist
        var seen = Set(combined)
        for aid in aids where aid > 0 {
            let token = "av_\(aid)"
            if seen.contains(token) {
                combined.removeAll { $0 == token }
            } else {
                seen.insert(token)
            }
            combined.append(token)
        }
        if combined.count > 24 {
            combined = Array(combined.suffix(24))
        }
        cursors.webLastShowlist = combined
    }

    public mutating func recordAppBatch(maxIdx: Int?, isRefresh: Bool) {
        if let maxIdx, maxIdx > cursors.appTopIdx {
            cursors.appTopIdx = maxIdx
        }
        if isRefresh {
            cursors.appFlushCount += 1
        }
    }

    public mutating func resetAppCursor() {
        cursors.appTopIdx = 0
    }

    public mutating func resetLocalFilters() {
        watches.removeAll()
        exposures.removeAll()
        dislikedBVIDs.removeAll()
        dislikedOwnerMids.removeAll()
        currentBatchID += 1
    }

    public mutating func resetAll() {
        resetLocalFilters()
        cursors = FeedCursorState()
    }

    public mutating func prune(now: TimeInterval) {
        dislikedBVIDs = dislikedBVIDs.filter { (now - $0.value) < Self.defaultDislikeTTL }
        if dislikedBVIDs.count > 1000 {
            let trimmed = dislikedBVIDs.sorted { $0.value > $1.value }.prefix(1000)
            dislikedBVIDs = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        dislikedOwnerMids = dislikedOwnerMids.filter { (now - $0.value) < Self.defaultDislikeTTL }
        if dislikedOwnerMids.count > 500 {
            let trimmed = dislikedOwnerMids.sorted { $0.value > $1.value }.prefix(500)
            dislikedOwnerMids = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        if watches.count > 2500 {
            let trimmed = watches.sorted { $0.value.updatedAt > $1.value.updatedAt }.prefix(2500)
            watches = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        if exposures.count > 3500 {
            let trimmed = exposures.sorted { $0.value.lastSeenAt > $1.value.lastSeenAt }.prefix(3500)
            exposures = Dictionary(uniqueKeysWithValues: trimmed.map { ($0.key, $0.value) })
        }

        if cursors.webLastShowlist.count > 24 {
            cursors.webLastShowlist = Array(cursors.webLastShowlist.suffix(24))
        }
    }
}
