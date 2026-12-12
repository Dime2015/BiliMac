import SwiftUI

// 番剧 / 国创 / 电影 / 纪录片 / 电视剧 / 综艺 (PGC) played in the app. An episode is an ordinary archive (bvid, aid,
// cid) as well, so it opens in the video page with the usual player, danmaku and comments; only the play URL, the
// history report and the 选集 list are the PGC ones.

/// What the PGC play URL and the history report need to know about an episode.
struct EpisodeRef: Hashable {
    let id: Int          // ep_id
    let season: Int      // season_id
    let seasonType: Int  // 1 番剧, 2 电影, 3 纪录片, 4 国创, 5 电视剧, 7 综艺
}

struct Episode: Identifiable, Hashable {
    let id: Int
    let aid: Int
    let bvid: String
    let cid: Int
    /// 第1话 凡人风起天南1 (or just the long title for films and specials).
    let title: String
    let cover: URL?
    /// 会员 / 限免 / 预告 / 付费 …
    let badge: String?
    let duration: Int
}

struct SeasonLink: Identifiable, Hashable {
    let id: Int
    let title: String
}

struct SeasonDetail {
    let id: Int
    let type: Int
    let title: String
    let cover: URL?
    let episodes: [Episode]
    /// Other seasons of the same series (第二季, 剧场版 …), this one included.
    let seasons: [SeasonLink]
    /// The episode the account watched last, if any.
    let lastEpisode: Int?

    /// Where opening the season starts: where the account left off, else the first episode.
    var startEpisode: Episode? { episodes.first { $0.id == lastEpisode } ?? episodes.first }

    func card(_ e: Episode) -> VideoCard {
        VideoCard(bvid: e.bvid, cid: e.cid, aid: e.aid, title: "\(title) \(e.title)", cover: e.cover ?? cover, owner: "",
                  duration: e.duration, episode: EpisodeRef(id: e.id, season: id, seasonType: type))
    }

    func episode(after id: Int) -> Episode? {
        guard let i = episodes.firstIndex(where: { $0.id == id }), i + 1 < episodes.count else { return nil }
        return episodes[i + 1]
    }

    func episode(before id: Int) -> Episode? {
        guard let i = episodes.firstIndex(where: { $0.id == id }), i > 0 else { return nil }
        return episodes[i - 1]
    }

    static func parse(_ r: JSON) -> SeasonDetail? {
        guard let id = r.int("season_id") else { return nil }
        func episode(_ e: JSON) -> Episode? {
            guard let id = e.int("id") ?? e.int("ep_id"), let aid = e.int("aid"), let bvid = e.str("bvid"), !bvid.isEmpty,
                  let cid = e.int("cid") else { return nil }
            let short = e.str("title") ?? "", long = e.str("long_title") ?? ""
            var title = e.str("show_title") ?? ""
            if title.isEmpty { title = Int(short) != nil ? Lf("第%@话 %@", short, long) : [short, long].filter { !$0.isEmpty }.joined(separator: " ") }
            let badge = e.obj("badge_info")?.str("text") ?? e.str("badge")
            return Episode(id: id, aid: aid, bvid: bvid, cid: cid, title: title.trimmingCharacters(in: .whitespaces),
                           cover: imageURL(e.str("cover")), badge: (badge?.isEmpty ?? true) ? nil : badge,
                           duration: (e.int("duration") ?? 0) / 1000)
        }
        var episodes = r.arr("episodes").compactMap(episode)
        // A season with nothing in 正片 yet (only trailers or extras) keeps them in its sections.
        if episodes.isEmpty { episodes = r.arr("section").first?.arr("episodes").compactMap(episode) ?? [] }
        let title = r.str("season_title").flatMap { $0.isEmpty ? nil : $0 } ?? r.str("title") ?? ""
        let seasons = r.arr("seasons").compactMap { s -> SeasonLink? in
            guard let sid = s.int("season_id") else { return nil }
            return SeasonLink(id: sid, title: s.str("season_title") ?? s.str("title") ?? "")
        }
        return SeasonDetail(id: id, type: r.int("type") ?? r.int("season_type") ?? 1, title: r.str("title") ?? title,
                            cover: imageURL(r.str("cover")), episodes: episodes, seasons: seasons,
                            lastEpisode: r.obj("user_status")?.obj("progress")?.int("last_ep_id"))
    }
}

extension BiliAPI {
    func season(id: Int? = nil, episode: Int? = nil) async throws -> SeasonDetail {
        var p: [String: String] = [:]
        if let id { p["season_id"] = "\(id)" }
        if let episode { p["ep_id"] = "\(episode)" }
        let r = try await get("https://api.bilibili.com/pgc/view/web/season", p)
        guard let s = SeasonDetail.parse(r) else { throw APIError(description: L("剧集信息解析失败")) }
        return s
    }

    /// The PGC play URL. Throws `PlayBlock` when the episode can't be played in full here: a 试看 clip for
    /// 大会员 / paid episodes, or nothing with the reason (region licence, DRM).
    func pgcPlayInfo(episode: Int, cid: Int) async throws -> PlayInfo {
        let r = try await get("https://api.bilibili.com/pgc/player/web/v2/playurl", [
            "ep_id": "\(episode)", "cid": "\(cid)", "qn": "127", "fnval": "4048", "fnver": "0", "fourk": "1",
            "support_multi_audio": "true", "from_client": "BROWSER", "drm_tech_type": "2",
        ], referer: "https://www.bilibili.com/bangumi/play/ep\(episode)")
        let web = URL(string: "https://www.bilibili.com/bangumi/play/ep\(episode)")
        let reason = r.obj("play_check")?.str("limit_play_reason") ?? ""
        let v = r.obj("video_info") ?? [:]
        if v.bool("is_drm") == true {
            throw PlayBlock.unavailable(PlayNotice(message: L("这一集有版权加密（DRM），只能在 B 站官方播放器里看"),
                                                   action: L("在浏览器中打开"), url: web))
        }
        if let dash = v.obj("dash"), !dash.arr("video").isEmpty {
            let progress = r.obj("play_view_business_info")?.obj("user_status")?.obj("watch_progress")
            let last = progress?.int("last_ep_id") == episode ? progress?.double("last_time") : nil
            return try Self.parsePlayInfo(v, dash: dash, lastPlayTime: last, lastPlayCid: cid)
        }
        if reason == "AREA_LIMIT" {
            throw PlayBlock.unavailable(PlayNotice(message: L("这部作品在你所在的地区不能观看（B 站按地区授权版权）"),
                                                   action: L("在浏览器中打开"), url: web))
        }
        let vip = v.int("status") == 13
        let notice = PlayNotice(message: vip ? L("大会员专享：开通大会员后可以看完整版") : L("付费内容：购买后可以看完整版"),
                                action: vip ? L("开通大会员") : L("去购买"), url: web)
        let durl = v.arr("durl").first ?? v.arr("durls").first?.arr("durl").first
        if let durl, let clip = PreviewClip(durl, fullDuration: Double(v.int("timelength") ?? 0) / 1000, quality: v.int("quality") ?? 0) {
            throw PlayBlock.clip(clip, notice)
        }
        throw PlayBlock.unavailable(notice)
    }
}

/// The 选集 list on an episode's video page.
struct EpisodeList: View {
    @EnvironmentObject var app: AppModel
    let season: SeasonDetail
    let current: Int?
    let onSelect: (Episode) -> Void

    var body: some View {
        Group {
            HStack {
                Text(L("选集")).font(.system(size: 15, weight: .bold))
                Spacer()
                let i = season.episodes.firstIndex { $0.id == current }
                Text(verbatim: "\((i ?? 0) + 1) / \(season.episodes.count)")
                    .font(.system(size: 12)).foregroundStyle(Theme.text2)
            }
            .padding(.horizontal, 4).padding(.bottom, 4)
            if season.seasons.count > 1 {
                FlowLayout(spacing: 6) {
                    ForEach(season.seasons) { s in
                        let on = s.id == season.id
                        Button { if !on { app.openSeason(s.id, replacing: true) } } label: {
                            Text(s.title).font(.system(size: 12, weight: on ? .bold : .regular))
                                .foregroundStyle(on ? Theme.onPrimary : Theme.text)
                                .padding(.horizontal, 10).frame(height: 26)
                                .background(on ? Theme.primary : Theme.chip, in: Capsule())
                        }
                        .buttonStyle(.pressable)
                    }
                }
                .padding(.horizontal, 4).padding(.bottom, 8)
            }
            if season.episodes.count > 10 {
                // A long series scrolls in a box of its own, opened at the episode playing.
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) { rows }
                    }
                    .frame(height: 440)
                    .onAppear { if let current { proxy.scrollTo(current, anchor: .center) } }
                }
            } else {
                rows
            }
        }
    }

    private var rows: some View {
        ForEach(season.episodes) { e in
            let on = e.id == current
            Button { if !on { onSelect(e) } } label: {
                    HStack(spacing: 8) {
                        Text(e.title).lineLimit(1)
                        Spacer(minLength: 4)
                        if let b = e.badge {
                            Text(b).font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Theme.pink, in: RoundedRectangle(cornerRadius: 3))
                        }
                        if e.duration > 0 {
                            Text(formatDuration(e.duration)).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Theme.text3)
                        }
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(on ? Theme.pink : Theme.text)
                    .padding(.horizontal, 10).frame(height: 36)
                    .background(on ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .id(e.id)
        }
    }
}
