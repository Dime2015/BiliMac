import XCTest
@testable import BiliMacState

final class FeedIntelligenceTests: XCTestCase {
    private struct StubCard: Equatable {
        let bvid: String
        let ownerMid: Int?
    }

    func testCompletionDetectionThresholds() {
        XCTAssertTrue(FeedIntelligenceState.isCompleted(progress: 12, duration: 120, reachedEnd: true))
        XCTAssertTrue(FeedIntelligenceState.isCompleted(progress: -1, duration: 120, reachedEnd: false))
        XCTAssertTrue(FeedIntelligenceState.isCompleted(progress: 80, duration: 81, reachedEnd: false))
        XCTAssertTrue(FeedIntelligenceState.isCompleted(progress: 93, duration: 100, reachedEnd: false))
        XCTAssertFalse(FeedIntelligenceState.isCompleted(progress: 511, duration: 723, reachedEnd: false))
        XCTAssertFalse(FeedIntelligenceState.isCompleted(progress: 10, duration: 100, reachedEnd: false))
        XCTAssertFalse(FeedIntelligenceState.isCompleted(progress: 0, duration: 0, reachedEnd: false))
    }

    func testRelatedPromotionRejectsShortBounceAndAcceptsRealWatch() {
        // Bounced after 8s on a 10-minute video: must NOT pollute home recommendations.
        XCTAssertFalse(FeedIntelligenceState.shouldPromoteRelated(realPlayed: 8, progress: 8, duration: 600, completed: false))
        // Watched >= 30s genuinely: allowed to promote related videos.
        XCTAssertTrue(FeedIntelligenceState.shouldPromoteRelated(realPlayed: 35, progress: 35, duration: 600, completed: false))
        // Short 24s clip watched >= 10s (and >= 35%) or completed: allowed.
        XCTAssertTrue(FeedIntelligenceState.shouldPromoteRelated(realPlayed: 11, progress: 11, duration: 24, completed: false))
        XCTAssertTrue(FeedIntelligenceState.shouldPromoteRelated(realPlayed: 18, progress: 24, duration: 24, completed: true))
    }

    func testExposureCountingAcrossBatchesClickOverrideAndCooldown() {
        var state = FeedIntelligenceState()
        let t0: TimeInterval = 1_700_000_000

        // Repeated calls in the same feed batch must count only once.
        state.recordExposure(bvid: "BV1skip", now: t0)
        state.recordExposure(bvid: "BV1skip", now: t0 + 5)
        state.recordExposure(bvid: "BV1skip", now: t0 + 10)
        XCTAssertEqual(state.exposures["BV1skip"]?.count, 1)
        XCTAssertEqual(state.evaluate(bvid: "BV1skip", ownerMid: 100, now: t0 + 15), .keep)

        // Batch 2 -> count 2 (still keep), Batch 3 -> count 3 (softDrop).
        state.beginFeedBatch()
        state.recordExposure(bvid: "BV1skip", now: t0 + 60)
        XCTAssertEqual(state.exposures["BV1skip"]?.count, 2)
        XCTAssertEqual(state.evaluate(bvid: "BV1skip", ownerMid: 100, now: t0 + 65), .keep)

        state.beginFeedBatch()
        state.recordExposure(bvid: "BV1skip", now: t0 + 120)
        XCTAssertEqual(state.exposures["BV1skip"]?.count, 3)
        XCTAssertEqual(state.evaluate(bvid: "BV1skip", ownerMid: 100, now: t0 + 180), .softDrop)

        // After 14-day cooldown expires, card becomes eligible again.
        XCTAssertEqual(
            state.evaluate(bvid: "BV1skip", ownerMid: 100, now: t0 + 120 + FeedIntelligenceState.defaultExposureCooldown + 1),
            .keep
        )

        // Clicking a card clears exposure-based suppression permanently.
        state.recordClick(bvid: "BV1skip", now: t0 + 200)
        XCTAssertEqual(state.evaluate(bvid: "BV1skip", ownerMid: 100, now: t0 + 201), .keep)
    }

    func testHardDropSoftFallbackAndWatchCompletionPreservation() {
        var state = FeedIntelligenceState()
        let t0: TimeInterval = 1_700_000_000

        // Noise (<2s progress and <2s played) is ignored.
        state.recordWatch(bvid: "BV1noise", aid: 1, ownerMid: 10, progress: 1, duration: 300, realPlayed: 1, reachedEnd: false, now: t0)
        XCTAssertNil(state.watches["BV1noise"])

        // Half-watched video -> softDrop.
        state.recordWatch(bvid: "BV1half", aid: 2, ownerMid: 11, progress: 200, duration: 600, realPlayed: 45, reachedEnd: false, now: t0)
        XCTAssertEqual(state.evaluate(bvid: "BV1half", ownerMid: 11, now: t0 + 5), .softDrop)

        // Completed video -> hardDrop (preserved even if briefly re-opened later).
        state.recordWatch(bvid: "BV1done", aid: 3, ownerMid: 12, progress: 80, duration: 81, realPlayed: 80, reachedEnd: false, now: t0)
        XCTAssertEqual(state.evaluate(bvid: "BV1done", ownerMid: 12, now: t0 + 5), .hardDrop)
        state.recordWatch(bvid: "BV1done", aid: 3, ownerMid: 12, progress: 5, duration: 81, realPlayed: 5, reachedEnd: false, now: t0 + 100)
        XCTAssertTrue(state.watches["BV1done"]?.completed == true)

        // Dislike video + UP主 -> hardDrop.
        state.recordDislike(bvid: "BV1bad", ownerMid: 99, blockOwner: true, now: t0)
        XCTAssertEqual(state.evaluate(bvid: "BV1bad", ownerMid: 99, now: t0 + 10), .hardDrop)
        XCTAssertEqual(state.evaluate(bvid: "BV1otherFromSameUP", ownerMid: 99, now: t0 + 10), .hardDrop)

        let cards = [
            StubCard(bvid: "BV1done", ownerMid: 12),
            StubCard(bvid: "BV1bad", ownerMid: 99),
            StubCard(bvid: "BV1otherFromSameUP", ownerMid: 99),
            StubCard(bvid: "BV1half", ownerMid: 11),
            StubCard(bvid: "BV1fresh", ownerMid: 20),
        ]
        let res = state.filterCards(cards, bvid: \.bvid, ownerMid: \.ownerMid, now: t0 + 20)
        XCTAssertEqual(res.kept, [StubCard(bvid: "BV1fresh", ownerMid: 20)])
        XCTAssertEqual(res.softFallback, [StubCard(bvid: "BV1half", ownerMid: 11)])
        XCTAssertEqual(res.hardDropped, 3)
        XCTAssertEqual(res.softDropped, 1)
    }

    func testWebAndAppCursorContinuity() {
        var state = FeedIntelligenceState()
        let t0: TimeInterval = 1_700_000_000

        let p1 = state.nextWebParams(now: t0)
        XCTAssertEqual(p1.freshIdx, 1)
        XCTAssertEqual(p1.freshIdx1h, 1)
        XCTAssertEqual(p1.brush, 1)
        XCTAssertNil(p1.lastShowlist)

        state.recordWebShown(aids: [101, 102, 101])
        let p2 = state.nextWebParams(now: t0 + 30)
        XCTAssertEqual(p2.freshIdx, 2)
        XCTAssertEqual(p2.freshIdx1h, 2)
        XCTAssertEqual(p2.brush, 2)
        XCTAssertEqual(p2.lastShowlist, "av_102,av_101")

        // After 1 hour, freshIdx1h resets back to 1 while freshIdx continues rising.
        let p3 = state.nextWebParams(now: t0 + 3601)
        XCTAssertEqual(p3.freshIdx, 3)
        XCTAssertEqual(p3.freshIdx1h, 1)
        XCTAssertEqual(p3.brush, 3)

        // App cursor tracks max idx monotonically across batches and increments flush on refresh.
        state.recordAppBatch(maxIdx: 1797258187, isRefresh: true)
        XCTAssertEqual(state.cursors.appTopIdx, 1797258187)
        XCTAssertEqual(state.cursors.appFlushCount, 1)
        state.recordAppBatch(maxIdx: 1797258170, isRefresh: false)
        XCTAssertEqual(state.cursors.appTopIdx, 1797258187)
        XCTAssertEqual(state.cursors.appFlushCount, 1)
        state.resetAppCursor()
        XCTAssertEqual(state.cursors.appTopIdx, 0)
    }

    func testMergeRemoteHistoryPruningAndCodableRoundTrip() throws {
        var state = FeedIntelligenceState()
        let now: TimeInterval = 1_700_000_000
        state.recordWatch(bvid: "BV1localDone", aid: 10, ownerMid: 1, progress: 50, duration: 50, realPlayed: 50, reachedEnd: true, now: now)

        // Older remote history claiming incomplete watch must NOT clear local completion.
        state.mergeRemoteHistory([
            (bvid: "BV1localDone", aid: 10, ownerMid: 1, progress: 12, duration: 50, viewedAt: now - 100),
            (bvid: "BV1remoteDone", aid: 11, ownerMid: 2, progress: -1, duration: 240, viewedAt: now - 200),
            (bvid: "BV1remoteBounce", aid: 12, ownerMid: 3, progress: 9, duration: 600, viewedAt: now - 300),
        ], now: now)

        XCTAssertTrue(state.watches["BV1localDone"]?.completed == true)
        XCTAssertTrue(state.watches["BV1remoteDone"]?.completed == true)
        XCTAssertFalse(state.watches["BV1remoteBounce"]?.completed == true)
        XCTAssertEqual(state.evaluate(bvid: "BV1remoteDone", ownerMid: 2, now: now), .hardDrop)
        XCTAssertEqual(state.evaluate(bvid: "BV1remoteBounce", ownerMid: 3, now: now), .softDrop)

        // Expired dislikes are pruned; Codable round-trips intact.
        state.dislikedBVIDs["BV1expired"] = now - FeedIntelligenceState.defaultDislikeTTL - 10
        state.dislikedBVIDs["BV1freshDislike"] = now - 60
        state.prune(now: now)
        XCTAssertNil(state.dislikedBVIDs["BV1expired"])
        XCTAssertNotNil(state.dislikedBVIDs["BV1freshDislike"])

        let data = try JSONEncoder().encode(state)
        let decoded = try JSONDecoder().decode(FeedIntelligenceState.self, from: data)
        XCTAssertEqual(decoded, state)
    }
}
