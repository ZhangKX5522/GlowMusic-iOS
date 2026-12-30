import Foundation

/// 纯 Swift 原生网易云播客与批量下载流扩展（参照 TH911/NeteaseCloudMusicApi 实测直连端点）：
/// - 播客节目单搜索：`/api/cloudsearch/pc` (`type=1009`)
/// - 播客单集（声音）搜索：`/api/search/voice/get`
/// - 播客详情与分页剧集：`/api/djradio/v2/get`、`/api/dj/program/byradio`、`/api/dj/program/detail`
/// - 播客发现/推荐/榜单/订阅：`/api/djradio/personalize/rcmd`、`/api/djradio/recommend/v1`、`/api/djradio/toplist`、`/api/program/toplist/v1`、`/api/djradio/get/subed`、`/api/djradio/sub`
/// - 下载流解析：主通道 `/api/song/enhance/player/url/v1`（支持批量 ids，不扣 VIP 下载额度），备用 `/api/song/enhance/download/url/v1`，内置试听与付费语音双重拦截
extension NativeNeteaseService {

    enum DownloadResolveOutcome: Sendable {
        case ready(DirectStream)
        case restricted(reason: String)
        case failed(reason: String)
    }

    // MARK: - Podcast Search

    func searchPodcastShows(query: String, limit: Int = 18, offset: Int = 0) async -> Result<[PodcastShow], Error> {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .success([]) }
        let cookie = savedCookie()
        let res = await fetchJSONResult(
            "https://music.163.com/api/cloudsearch/pc",
            method: "POST",
            form: [("s", q), ("type", "1009"), ("limit", "\(limit)"), ("offset", "\(offset)")],
            cookie: cookie
        )
        switch res {
        case .success(let json):
            let raw = ((json["result"] as? [String: Any])?["djRadios"] as? [[String: Any]]) ?? []
            return .success(raw.compactMap { Self.parsePodcastShow($0) })
        case .failure(let err):
            return .failure(err)
        }
    }

    func searchPodcastEpisodes(query: String, limit: Int = 24, offset: Int = 0) async -> Result<[TrackItem], Error> {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .success([]) }
        let cookie = savedCookie()
        let res = await fetchJSONResult(
            "https://music.163.com/api/search/voice/get",
            method: "POST",
            form: [("keyword", q), ("scene", "normal"), ("limit", "\(limit)"), ("offset", "\(offset)")],
            cookie: cookie
        )
        switch res {
        case .success(let json):
            let resources = ((json["data"] as? [String: Any])?["resources"] as? [[String: Any]]) ?? []
            let episodes = resources.compactMap { entry -> TrackItem? in
                guard let base = entry["baseInfo"] as? [String: Any] else { return nil }
                return Self.parsePodcastProgram(base)
            }
            return .success(episodes)
        case .failure(let err):
            return .failure(err)
        }
    }

    func searchPodcasts(query: String) async -> PodcastSearchResult {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return .empty }
        async let showsRes = searchPodcastShows(query: q, limit: 16, offset: 0)
        async let episodesRes = searchPodcastEpisodes(query: q, limit: 24, offset: 0)
        let (sRes, eRes) = await (showsRes, episodesRes)

        var shows: [PodcastShow] = []
        var episodes: [TrackItem] = []
        var anySuccess = false
        var firstError: String?

        switch sRes {
        case .success(let list):
            shows = list
            anySuccess = true
        case .failure(let err):
            firstError = firstError ?? err.localizedDescription
        }
        switch eRes {
        case .success(let list):
            episodes = list
            anySuccess = true
        case .failure(let err):
            firstError = firstError ?? err.localizedDescription
        }

        return PodcastSearchResult(
            shows: shows,
            episodes: episodes,
            succeeded: anySuccess,
            errorMessage: anySuccess ? nil : (firstError ?? "网易云播客搜索失败")
        )
    }

    // MARK: - Podcast Show Detail & Paginated Episodes

    func fetchPodcastShowDetail(radioId: String) async throws -> PodcastShow {
        let rid = radioId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else {
            throw NSError(domain: "GlowMusic", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的播客节目 ID"])
        }
        let cookie = savedCookie()
        let json = try await fetchJSON(
            "https://music.163.com/api/djradio/v2/get",
            method: "POST",
            form: [("id", rid)],
            cookie: cookie
        )
        guard let data = json["data"] as? [String: Any],
              let show = Self.parsePodcastShow(data) else {
            throw NSError(domain: "GlowMusic", code: 404, userInfo: [NSLocalizedDescriptionKey: "未能加载该播客节目详情"])
        }
        return show
    }

    func fetchPodcastEpisodes(
        radioId: String,
        limit: Int = 50,
        offset: Int = 0,
        ascending: Bool = false
    ) async throws -> PodcastEpisodePage {
        let rid = radioId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else {
            throw NSError(domain: "GlowMusic", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的播客节目 ID"])
        }
        let cookie = savedCookie()
        let safeLimit = max(1, min(100, limit))
        let json = try await fetchJSON(
            "https://music.163.com/api/dj/program/byradio",
            method: "POST",
            form: [
                ("radioId", rid),
                ("limit", "\(safeLimit)"),
                ("offset", "\(max(0, offset))"),
                ("asc", ascending ? "true" : "false"),
            ],
            cookie: cookie,
            timeout: 12
        )
        let rawList = (json["programs"] as? [[String: Any]]) ?? []
        let episodes = rawList.compactMap { Self.parsePodcastProgram($0) }
        let total = (json["count"] as? Int) ?? episodes.count
        let more = (json["more"] as? Bool) ?? (offset + episodes.count < total)
        return PodcastEpisodePage(episodes: episodes, totalCount: total, hasMore: more)
    }

    // MARK: - Podcast Discovery, Charts & Subscriptions

    func fetchPodcastHomeSections() async -> (sections: [PodcastHomeSection], subscribed: [PodcastShow]) {
        let cookie = savedCookie()
        let loggedIn = Self.hasMusicU(cookie)

        async let subTask: [PodcastShow] = loggedIn ? (await fetchSubscribedPodcasts()) : []
        async let personalizeTask = try? fetchJSON("https://music.163.com/api/djradio/personalize/rcmd", method: "POST", form: [("limit", "10")], cookie: cookie)
        async let recTask = try? fetchJSON("https://music.163.com/api/djradio/recommend/v1", method: "POST", form: [], cookie: cookie)
        async let topShowTask = try? fetchJSON("https://music.163.com/api/djradio/toplist", method: "POST", form: [("limit", "16"), ("offset", "0"), ("type", "1")], cookie: cookie)
        async let topProgTask = try? fetchJSON("https://music.163.com/api/program/toplist/v1", method: "POST", form: [("limit", "16"), ("offset", "0")], cookie: cookie)

        let (subShows, persJson, recJson, topShowJson, topProgJson) = await (subTask, personalizeTask, recTask, topShowTask, topProgTask)

        var sections: [PodcastHomeSection] = []

        if !subShows.isEmpty {
            sections.append(PodcastHomeSection(
                id: "podcast-subscribed",
                title: "我的订阅播客",
                subtitle: "已同步网易云订阅 · \(subShows.count) 档",
                shows: subShows,
                episodes: []
            ))
        }

        let persShows = ((persJson?["data"] as? [[String: Any]]) ?? []).compactMap { Self.parsePodcastShow($0) }
        let recShows = ((recJson?["djRadios"] as? [[String: Any]]) ?? []).compactMap { Self.parsePodcastShow($0) }
        var seenShowIds = Set<String>()
        let curatedShows = (persShows + recShows).filter { seenShowIds.insert($0.id).inserted }
        if !curatedShows.isEmpty {
            sections.append(PodcastHomeSection(
                id: "podcast-curated",
                title: "精选推荐播客",
                subtitle: "网易云播客精选节目单",
                shows: Array(curatedShows.prefix(14)),
                episodes: []
            ))
        }

        let topEpisodes: [TrackItem] = ((topProgJson?["toplist"] as? [[String: Any]]) ?? []).compactMap { row -> TrackItem? in
            guard let prog = row["program"] as? [String: Any] else { return nil }
            return Self.parsePodcastProgram(prog)
        }
        if !topEpisodes.isEmpty {
            sections.append(PodcastHomeSection(
                id: "podcast-hot-episodes",
                title: "热门单集声音榜",
                subtitle: "点击即可在线播放或加入播客列表",
                shows: [],
                episodes: Array(topEpisodes.prefix(12))
            ))
        }

        let hotShows = ((topShowJson?["toplist"] as? [[String: Any]]) ?? []).compactMap { Self.parsePodcastShow($0) }
        if !hotShows.isEmpty {
            sections.append(PodcastHomeSection(
                id: "podcast-hot-shows",
                title: "热门播客榜",
                subtitle: "按近期播放热度实时更新",
                shows: Array(hotShows.prefix(16)),
                episodes: []
            ))
        }

        return (sections, subShows)
    }

    func fetchSubscribedPodcasts(limit: Int = 60, offset: Int = 0) async -> [PodcastShow] {
        let cookie = savedCookie()
        guard Self.hasMusicU(cookie) else { return [] }
        guard let json = try? await fetchJSON(
            "https://music.163.com/api/djradio/get/subed",
            method: "POST",
            form: [("limit", "\(limit)"), ("offset", "\(offset)"), ("total", "true")],
            cookie: cookie
        ) else {
            return []
        }
        let raw = (json["djRadios"] as? [[String: Any]]) ?? []
        return raw.compactMap { item -> PodcastShow? in
            guard var show = Self.parsePodcastShow(item) else { return nil }
            show.isSubscribed = true
            return show
        }
    }

    func setPodcastSubscribed(radioId: String, subscribed: Bool) async throws -> Bool {
        let cookie = savedCookie()
        guard Self.hasMusicU(cookie) else {
            throw NSError(domain: "GlowMusic", code: 401, userInfo: [NSLocalizedDescriptionKey: "请先在设置中登录网易云音乐账号后再订阅播客"])
        }
        let rid = radioId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty else {
            throw NSError(domain: "GlowMusic", code: 400, userInfo: [NSLocalizedDescriptionKey: "无效的播客 ID"])
        }
        let csrf = Self.extractCsrfToken(from: cookie)
        var url = "https://music.163.com/api/djradio/\(subscribed ? "sub" : "unsub")"
        if !csrf.isEmpty {
            url += "?csrf_token=\(csrf)"
        }
        let json = try await fetchJSON(
            url,
            method: "POST",
            form: [("id", rid)],
            cookie: cookie
        )
        let code = (json["code"] as? Int) ?? 0
        if code == 301 || code == 401 {
            throw NSError(domain: "GlowMusic", code: 401, userInfo: [NSLocalizedDescriptionKey: "网易云登录态已过期，请重新登录"])
        }
        if code == 200 || code == 400 {
            return true
        }
        let msg = (json["msg"] as? String) ?? (json["message"] as? String) ?? "订阅操作失败 (code \(code))"
        throw NSError(domain: "GlowMusic", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    // MARK: - JIT Download Stream Resolver (主通道 player/url/v1 + 备用 download/url/v1 + VIP/付费双校验)

    /// 供下载引擎启动前即时解析完整可下载音频直链：
    /// 1. 优先使用 `player/url/v1`（音质更高、不扣黑胶 VIP 下载次数配额、支持播客 `mainSong.id`）
    /// 2. 严格拦截 `freeTrialInfo != nil`（30s VIP 试听）、`programFeeType > 0 && !isPurchased`（付费播客），以及实测中出现的 26KB 付费语音提示文件
    /// 3. 主通道为空时回退尝试 `download/url/v1`
    func resolveDownloadableStream(
        for track: TrackItem,
        quality: NetEaseQuality
    ) async -> DownloadResolveOutcome {
        if track.isLikelyPaidRestrictedPodcast {
            return .restricted(reason: "付费播客未购买，已跳过")
        }

        let sid = track.rawId
            .replacingOccurrences(of: #"^(?:ne-song:|ne-ep:|ne:)"#, with: "", options: [.regularExpression, .caseInsensitive])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sid.isEmpty, sid.allSatisfy(\.isNumber) else {
            return .failed(reason: "无效的网易云音频 ID")
        }

        if let direct = await resolveStream(rawSongId: sid, quality: quality) {
            if direct.isTrial {
                return .restricted(reason: "需网易云黑胶 VIP 解锁完整版（当前仅试听片段）")
            }
            if Self.isSuspiciouslyTinyPaidNotice(sizeBytes: direct.expectedSizeBytes, durationSec: track.durationSec, isPodcast: track.isPodcastEpisode, fee: direct.fee) {
                return .restricted(reason: "付费内容或版权受限，无法下载完整音频")
            }
            return .ready(direct)
        }

        // 备用通道：/api/song/enhance/download/url/v1
        if let fallback = await resolveDownloadFallbackStream(songId: sid, quality: quality) {
            if Self.isSuspiciouslyTinyPaidNotice(sizeBytes: fallback.expectedSizeBytes, durationSec: track.durationSec, isPodcast: track.isPodcastEpisode, fee: fallback.fee) {
                return .restricted(reason: "付费内容或版权受限，无法下载完整音频")
            }
            return .ready(fallback)
        }

        return .failed(reason: "未能获取到有效音频下载链接（可能受版权或登录权限限制）")
    }

    private func resolveDownloadFallbackStream(songId: String, quality: NetEaseQuality) async -> DirectStream? {
        let cookie = savedCookie()
        let level: String
        switch quality {
        case .hires: level = "hires"
        case .lossless: level = "lossless"
        case .exhigh: level = "exhigh"
        case .standard: level = "standard"
        }
        guard let json = try? await fetchJSON(
            "https://interface3.music.163.com/api/song/enhance/download/url/v1",
            method: "POST",
            form: [("id", songId), ("immerseType", "c51"), ("level", level)],
            cookie: cookie,
            timeout: 10
        ),
        let data = json["data"] as? [String: Any],
        let rawUrl = data["url"] as? String,
        rawUrl.hasPrefix("http") else {
            return nil
        }
        let httpsStr = rawUrl.replacingOccurrences(of: "http://", with: "https://", options: [.anchored, .caseInsensitive])
        guard let url = URL(string: httpsStr) else { return nil }
        let br = (data["br"] as? Int) ?? 128000
        let sizeVal = (data["size"] as? Int64) ?? Int64((data["size"] as? Int) ?? 0)
        let ext = ((data["type"] as? String)?.lowercased()).flatMap { $0.isEmpty ? nil : $0 } ?? "mp3"
        let feeVal = data["fee"] as? Int
        let cookieHeader = cookie.isEmpty ? Self.baseCookie : "\(Self.baseCookie); \(cookie)"
        let label = ext == "flac" ? "无损 FLAC" : (br >= 300_000 ? "极高 320k" : "标准音频")
        return DirectStream(
            url: url,
            ext: ext,
            qualityLabel: label,
            bitrateKbps: Int(round(Double(br) / 1000.0)),
            isTrial: false,
            headers: [
                "User-Agent": Self.defaultUA,
                "Referer": Self.referer,
                "Cookie": cookieHeader,
            ],
            expectedSizeBytes: sizeVal > 0 ? sizeVal : nil,
            fee: feeVal
        )
    }

    /// 拦截实测发现的付费播客“假成功”陷阱（`freeTrialInfo == nil` 但音频仅 ~26KB 的付费提示语音）
    static func isSuspiciouslyTinyPaidNotice(sizeBytes: Int64?, durationSec: Double, isPodcast: Bool, fee: Int?) -> Bool {
        guard let sizeBytes, sizeBytes > 0, durationSec >= 45 else { return false }
        // 最低合理码率 ~32kbps (~4KB/s)；如果 1 分钟以上节目文件不足 120KB 或不足预期体积的 15%，基本为付费提示音/试听截断
        let minExpectedBytes = Int64(durationSec * 3500.0)
        if sizeBytes < 120_000 && sizeBytes < minExpectedBytes {
            return true
        }
        if isPodcast && (fee ?? 0) > 0 && sizeBytes < Int64(durationSec * 2000.0) {
            return true
        }
        return false
    }

    // MARK: - Parsers

    static func parsePodcastShow(_ v: [String: Any]) -> PodcastShow? {
        guard let idVal = v["id"] else { return nil }
        let rid = "\(idVal)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rid.isEmpty, rid != "0" else { return nil }
        let name = ((v["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        let dj = v["dj"] as? [String: Any]
        let hostName = ((dj?["nickname"] as? String) ?? (v["creatorName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let hostAvatar = upgradeCover((dj?["avatarUrl"] as? String) ?? "", dim: 160)
        let cover = upgradeCover((v["picUrl"] as? String) ?? (v["intervenePicUrl"] as? String) ?? "", dim: 600)
        let category = ((v["category"] as? String) ?? (v["secondCategory"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = ((v["desc"] as? String) ?? (v["rcmdText"] as? String) ?? (v["rcmdtext"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let progCount = (v["programCount"] as? Int) ?? 0
        let subCount = (v["subCount"] as? Int) ?? 0
        let feeScope = (v["feeScope"] as? Int) ?? 0
        let subed = (v["subed"] as? Bool) ?? false
        let lastName = (v["lastProgramName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

        return PodcastShow(
            id: rid,
            name: name,
            hostName: hostName.isEmpty ? "网易云主播" : hostName,
            hostAvatarUrl: hostAvatar,
            coverUrl: cover,
            category: category,
            description: desc,
            programCount: progCount,
            subCount: subCount,
            feeScope: feeScope,
            isSubscribed: subed,
            lastProgramName: lastName?.isEmpty == false ? lastName : nil
        )
    }

    static func parsePodcastProgram(_ p: [String: Any]) -> TrackItem? {
        guard let progIdVal = p["id"] else { return nil }
        let programId = "\(progIdVal)".trimmingCharacters(in: .whitespacesAndNewlines)
        guard !programId.isEmpty else { return nil }

        let mainSong = (p["mainSong"] as? [String: Any]) ?? [:]
        let mainSongIdStr: String = {
            if let msId = mainSong["id"] { return "\(msId)" }
            if let mtId = p["mainTrackId"] { return "\(mtId)" }
            return ""
        }()
        guard !mainSongIdStr.isEmpty, mainSongIdStr.allSatisfy(\.isNumber) else { return nil }

        let name = ((p["name"] as? String) ?? (mainSong["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        let radio = (p["radio"] as? [String: Any]) ?? [:]
        let radioId = radio["id"].map { "\($0)" }
        let showName = ((radio["name"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dj = (p["dj"] as? [String: Any]) ?? (radio["dj"] as? [String: Any]) ?? [:]
        let hostName = ((dj["nickname"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let artistDisplay = !showName.isEmpty ? showName : (hostName.isEmpty ? "网易云播客" : hostName)

        let cover = [
            upgradeCover((p["coverUrl"] as? String) ?? "", dim: 600),
            upgradeCover((radio["picUrl"] as? String) ?? "", dim: 600),
            upgradeCover((p["blurCoverUrl"] as? String) ?? "", dim: 600),
        ].first { !$0.isEmpty } ?? ""

        let rawDur = (p["duration"] as? Double)
            ?? Double((p["duration"] as? Int) ?? (mainSong["duration"] as? Int) ?? 0)
        let durSec = rawDur > 1000 ? round(rawDur / 1000.0) : round(rawDur)

        let desc = ((p["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let createTime = (p["createTime"] as? Double)
            ?? Double((p["createTime"] as? Int64) ?? Int64((p["createTime"] as? Int) ?? 0))
        let serial = (p["serialNum"] as? Int) ?? (p["seqNo"] as? Int)
        let feeType = (p["programFeeType"] as? Int) ?? 0
        let buyed = (p["buyed"] as? Bool) ?? (p["buyedNew"] as? Bool) ?? false

        var traits: [String] = ["podcast"]
        if feeType > 0 && !buyed {
            traits.append("paid")
        }

        return TrackItem(
            id: "ne-ep:\(programId)",
            rawId: mainSongIdStr,
            backend: "netease",
            title: name,
            artist: artistDisplay,
            album: showName,
            durationSec: durSec,
            artworkUrl: cover,
            traits: traits,
            origin: TrackOrigin(provider: "netease", namespace: "program_id", songID: programId, storefront: nil),
            mediaKind: .podcastEpisode,
            podcastRadioId: radioId,
            podcastProgramId: programId,
            podcastShowName: showName.isEmpty ? nil : showName,
            episodeDescription: desc.isEmpty ? nil : desc,
            publishTimeMs: createTime > 0 ? createTime : nil,
            serialNumber: serial,
            programFeeType: feeType > 0 ? feeType : nil,
            isPurchased: feeType > 0 ? buyed : nil
        )
    }
}
