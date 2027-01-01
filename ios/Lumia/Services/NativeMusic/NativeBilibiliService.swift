import CoreImage.CIFilterBuiltins
import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// 纯 Swift 手机端原生哔哩哔哩（Bilibili）音乐服务（参考 UtopiaMusic 架构）：
/// - 内置 `buvid3/buvid4`（`/x/frontend/finger/spi`）与 WBI 签名（`/x/web-interface/nav` 64 字节混排表 + MD5）
/// - 支持 B 站官方音乐综合榜、新歌热推、音乐区热榜、分集多 P / 合集解析、视频与 UP 主搜索
/// - 支持 Web 扫码登录（`/x/passport-login/web/qrcode/*`）、Cookie 绑定与个人收藏夹/合集同步
/// - 支持 DASH 纯音频流提取（Hi-Res FLAC 30251 / 杜比 30250 / 192K 30280 / 132K 30232 / 64K 30216）与离线下载
actor NativeBilibiliService {
    static let shared = NativeBilibiliService()

    struct DirectStream: Sendable {
        var url: URL
        var backupUrls: [URL]
        var ext: String
        var mimeType: String
        var qualityLabel: String
        var bitrateKbps: Int
        var isTrial: Bool
        var headers: [String: String]
        var expectedSizeBytes: Int64?
    }

    private let session: URLSession
    private let defaults: UserDefaults
    private let cookieKey = "glowmusic.native.bilibili.cookie.v1"
    private let midKey = "glowmusic.native.bilibili.mid.v1"

    private static let defaultUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    static let referer = "https://www.bilibili.com/"

    private static let mixinKeyEncTab: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
        27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
        37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
        22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
    ]

    // 会话级风控与 WBI 签名缓存
    private var buvid3: String = ""
    private var buvid4: String = ""
    private var bNut: String = ""
    private var bLsid: String = ""
    private var wbiImgKey: String = ""
    private var wbiSubKey: String = ""
    private var wbiUpdatedAt: Date = .distantPast
    private var cidByBvid: [String: Int] = [:]

    init(defaults: UserDefaults = .standard) {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 16
        cfg.waitsForConnectivity = false
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        self.session = URLSession(configuration: cfg)
        self.defaults = defaults
    }

    // MARK: - Cookie & Credential Persistence (Keychain 优先)

    func savedCookie() -> String {
        KeychainCredentialStore.shared.readString(account: cookieKey, legacyDefaultsKey: cookieKey)
    }

    func saveCookie(_ raw: String) -> String {
        let normalized = Self.normalizeCookieString(raw)
        if normalized.isEmpty {
            KeychainCredentialStore.shared.delete(account: cookieKey, legacyDefaultsKey: cookieKey)
            defaults.removeObject(forKey: midKey)
        } else {
            KeychainCredentialStore.shared.writeString(normalized, account: cookieKey, legacyDefaultsKey: cookieKey)
        }
        return normalized
    }

    func saveRawCookie(_ raw: String) {
        _ = saveCookie(raw)
    }

    func clearCookie() {
        KeychainCredentialStore.shared.delete(account: cookieKey, legacyDefaultsKey: cookieKey)
        defaults.removeObject(forKey: midKey)
    }

    private static func normalizeCookieString(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if !trimmed.contains("=") {
            return "SESSDATA=\(trimmed)"
        }
        return trimmed
    }

    private func mergedCookieHeader(includeUserCookie: Bool = true) async -> String {
        await ensureBuvidCookies()
        var parts: [String] = []
        if !buvid3.isEmpty { parts.append("buvid3=\(buvid3)") }
        if !buvid4.isEmpty { parts.append("buvid4=\(buvid4)") }
        if !bNut.isEmpty { parts.append("b_nut=\(bNut)") }
        if !bLsid.isEmpty { parts.append("b_lsid=\(bLsid)") }
        if includeUserCookie {
            let user = savedCookie()
            if !user.isEmpty { parts.append(user) }
        }
        return parts.joined(separator: "; ")
    }

    // MARK: - Device Fingerprint (SPI buvid3/buvid4) & WBI Signing

    private func ensureBuvidCookies(forceRefresh: Bool = false) async {
        if !forceRefresh && !buvid3.isEmpty && !bNut.isEmpty {
            return
        }
        bNut = "\(Int(Date().timeIntervalSince1970))"
        let randHex = String(format: "%08X", UInt32.random(in: 0...UInt32.max))
        let tsHex = String(format: "%X", Int64(Date().timeIntervalSince1970 * 1000))
        bLsid = "\(randHex)_\(tsHex)"

        if let json = try? await rawGET("https://api.bilibili.com/x/frontend/finger/spi", cookieHeader: nil),
           let data = json["data"] as? [String: Any] {
            let b3 = (data["b_3"] as? String) ?? ""
            let b4 = (data["b_4"] as? String) ?? ""
            if !b3.isEmpty { buvid3 = b3 }
            if !b4.isEmpty { buvid4 = b4 }
        }
        if buvid3.isEmpty {
            buvid3 = "\(UUID().uuidString.uppercased())infoc"
        }
    }

    private func ensureWbiKeys(force: Bool = false) async {
        if !force && !wbiImgKey.isEmpty && !wbiSubKey.isEmpty && Date().timeIntervalSince(wbiUpdatedAt) < 1800 {
            return
        }
        let cookie = await mergedCookieHeader()
        guard let json = try? await rawGET("https://api.bilibili.com/x/web-interface/nav", cookieHeader: cookie),
              let data = json["data"] as? [String: Any],
              let wbi = data["wbi_img"] as? [String: Any],
              let imgUrl = wbi["img_url"] as? String,
              let subUrl = wbi["sub_url"] as? String else {
            return
        }
        let img = Self.extractWbiKey(from: imgUrl)
        let sub = Self.extractWbiKey(from: subUrl)
        if !img.isEmpty && !sub.isEmpty {
            wbiImgKey = img
            wbiSubKey = sub
            wbiUpdatedAt = Date()
        }
    }

    private static func extractWbiKey(from urlString: String) -> String {
        let last = urlString.split(separator: "/").last.map(String.init) ?? ""
        return last.split(separator: ".").first.map(String.init) ?? ""
    }

    static func signWbiParams(_ params: [String: String], imgKey: String, subKey: String, timestamp: Int? = nil) -> [(String, String)] {
        let combined = Array(imgKey + subKey)
        var mixinChars: [Character] = []
        mixinChars.reserveCapacity(32)
        for idx in mixinKeyEncTab where idx < combined.count {
            mixinChars.append(combined[idx])
            if mixinChars.count == 32 { break }
        }
        let mixinKey = String(mixinChars)

        var merged = params
        merged["wts"] = "\(timestamp ?? Int(Date().timeIntervalSince1970))"
        let sortedKeys = merged.keys.sorted()
        let forbidden = CharacterSet(charactersIn: "!'()*")

        var queryPairs: [(String, String)] = []
        var encodedParts: [String] = []
        for k in sortedKeys {
            let rawVal = merged[k] ?? ""
            let filtered = String(rawVal.unicodeScalars.filter { !forbidden.contains($0) })
            queryPairs.append((k, filtered))
            let ek = Self.wbiPercentEncode(k)
            let ev = Self.wbiPercentEncode(filtered)
            encodedParts.append("\(ek)=\(ev)")
        }
        let queryString = encodedParts.joined(separator: "&")
        let digest = Insecure.MD5.hash(data: Data((queryString + mixinKey).utf8))
        let wRid = digest.map { String(format: "%02x", $0) }.joined()
        queryPairs.append(("w_rid", wRid))
        return queryPairs
    }

    private static func wbiPercentEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: - HTTP Core

    private func rawGET(
        _ urlString: String,
        query: [(String, String)] = [],
        cookieHeader: String?,
        origin: String? = nil,
        referer: String? = nil,
        timeout: TimeInterval = 10
    ) async throws -> [String: Any] {
        guard let url = Self.buildURL(urlString, query: query) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.setValue(Self.defaultUA, forHTTPHeaderField: "User-Agent")
        req.setValue(referer ?? Self.referer, forHTTPHeaderField: "Referer")
        if let origin, !origin.isEmpty {
            req.setValue(origin, forHTTPHeaderField: "Origin")
        }
        if let cookieHeader, !cookieHeader.isEmpty {
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        let (data, _) = try await session.data(for: req)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        return obj
    }

    private func wbiGET(
        _ urlString: String,
        params: [String: String],
        origin: String? = nil,
        referer: String? = nil
    ) async throws -> [String: Any] {
        await ensureWbiKeys()
        let cookie = await mergedCookieHeader()
        let query: [(String, String)]
        if !wbiImgKey.isEmpty && !wbiSubKey.isEmpty {
            query = Self.signWbiParams(params, imgKey: wbiImgKey, subKey: wbiSubKey)
        } else {
            query = params.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }
        return try await rawGET(urlString, query: query, cookieHeader: cookie, origin: origin, referer: referer)
    }

    // MARK: - Web QR Login & Account Verification

    func startQRLogin() async -> QRStartResponse {
        do {
            let cookie = await mergedCookieHeader(includeUserCookie: false)
            let json = try await rawGET(
                "https://passport.bilibili.com/x/passport-login/web/qrcode/generate",
                cookieHeader: cookie,
                referer: "https://passport.bilibili.com/login"
            )
            guard (json["code"] as? Int) == 0,
                  let data = json["data"] as? [String: Any],
                  let qrUrl = data["url"] as? String,
                  let qrKey = data["qrcode_key"] as? String,
                  !qrUrl.isEmpty, !qrKey.isEmpty else {
                return QRStartResponse(ok: false, error: (json["message"] as? String) ?? "生成哔哩哔哩二维码失败")
            }
            let dataUrl = Self.renderQRCodeDataURL(qrUrl)
            return QRStartResponse(
                ok: true,
                key: qrKey,
                qrUrl: qrUrl,
                qrDataUrl: dataUrl,
                message: "请使用哔哩哔哩 App 扫码登录"
            )
        } catch {
            return QRStartResponse(ok: false, error: error.localizedDescription)
        }
    }

    func pollQRLogin(key: String) async throws -> (QRPollResponse, String?) {
        guard let url = Self.buildURL(
            "https://passport.bilibili.com/x/passport-login/web/qrcode/poll",
            query: [("qrcode_key", key)]
        ) else {
            return (QRPollResponse(ok: false, error: "二维码参数无效"), nil)
        }
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue(Self.defaultUA, forHTTPHeaderField: "User-Agent")
        req.setValue("https://passport.bilibili.com/login", forHTTPHeaderField: "Referer")
        let cookie = await mergedCookieHeader(includeUserCookie: false)
        if !cookie.isEmpty { req.setValue(cookie, forHTTPHeaderField: "Cookie") }

        let (data, resp) = try await session.data(for: req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let body = json["data"] as? [String: Any] else {
            return (QRPollResponse(ok: false, error: "解析扫码状态失败"), nil)
        }
        let code = (body["code"] as? Int) ?? -1
        switch code {
        case 0:
            var cookiePairs: [String: String] = [:]
            if let redirectStr = body["url"] as? String,
               let comps = URLComponents(string: redirectStr),
               let items = comps.queryItems {
                for it in items {
                    if let v = it.value, !v.isEmpty,
                       ["SESSDATA", "DedeUserID", "DedeUserID__ckMd5", "bili_jct"].contains(it.name) {
                        cookiePairs[it.name] = v
                    }
                }
            }
            if let http = resp as? HTTPURLResponse,
               let setCookie = http.value(forHTTPHeaderField: "Set-Cookie") {
                for token in setCookie.components(separatedBy: ",") {
                    let kv = token.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
                    let parts = kv.split(separator: "=", maxSplits: 1).map(String.init)
                    if parts.count == 2 {
                        let k = parts[0].trimmingCharacters(in: .whitespaces)
                        let v = parts[1].trimmingCharacters(in: .whitespaces)
                        if ["SESSDATA", "DedeUserID", "DedeUserID__ckMd5", "bili_jct"].contains(k), !v.isEmpty {
                            cookiePairs[k] = v
                        }
                    }
                }
            }
            if !cookiePairs.isEmpty {
                let merged = cookiePairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                return (
                    QRPollResponse(ok: true, code: 0, message: "登录成功", loggedIn: true),
                    merged
                )
            }
            return (QRPollResponse(ok: false, code: -1, message: "登录凭证提取失败", loggedIn: false), nil)
        case 86038:
            return (QRPollResponse(ok: true, code: 800, message: "二维码已过期，请重新生成", loggedIn: false), nil)
        case 86090:
            return (QRPollResponse(ok: true, code: 86090, message: "已扫码，请在哔哩哔哩 App 内确认", loggedIn: false), nil)
        default:
            return (QRPollResponse(ok: true, code: 86101, message: "等待扫码...", loggedIn: false), nil)
        }
    }

    func verifyAccount() async -> BilibiliAccountInfo {
        let userCookie = savedCookie()
        guard !userCookie.isEmpty else { return .empty }
        do {
            let cookie = await mergedCookieHeader(includeUserCookie: true)
            let json = try await rawGET("https://api.bilibili.com/x/web-interface/nav", cookieHeader: cookie)
            guard (json["code"] as? Int) == 0,
                  let data = json["data"] as? [String: Any],
                  (data["isLogin"] as? Bool) == true else {
                return BilibiliAccountInfo(
                    loggedIn: false,
                    mid: "",
                    nickname: "",
                    avatarUrl: "",
                    isVip: false,
                    vipLabel: "",
                    message: "登录凭证已过期"
                )
            }
            let midStr = Self.stringValue(data["mid"])
            let uname = (data["uname"] as? String) ?? "B站用户"
            let face = Self.normalizeImageURL((data["face"] as? String) ?? "")
            let vipStatus = (data["vipStatus"] as? Int) ?? 0
            let vipObj = data["vip"] as? [String: Any]
            let vipLabelObj = vipObj?["label"] as? [String: Any]
            let vipText = (vipLabelObj?["text"] as? String) ?? (vipStatus > 0 ? "大会员" : "普通账号")
            if !midStr.isEmpty {
                defaults.set(midStr, forKey: midKey)
            }
            return BilibiliAccountInfo(
                loggedIn: true,
                mid: midStr,
                nickname: uname,
                avatarUrl: face,
                isVip: vipStatus > 0,
                vipLabel: vipText.isEmpty ? (vipStatus > 0 ? "大会员" : "普通账号") : vipText,
                message: vipStatus > 0 ? "\(uname) · \(vipText)" : uname
            )
        } catch {
            return BilibiliAccountInfo(
                loggedIn: false,
                mid: "",
                nickname: "",
                avatarUrl: "",
                isVip: false,
                vipLabel: "",
                message: "网络验证失败"
            )
        }
    }

    // MARK: - Home Discovery & Official Music Charts

    func fetchOfficialCharts() async -> [CatalogCard] {
        [
            CatalogCard(
                id: "music-comprehensive",
                kind: "bili-chart",
                backend: "bilibili",
                title: "B 站音乐综合榜",
                subtitle: "哔哩哔哩官方 · 热度综合",
                badge: "哔哩哔哩",
                artworkUrl: ""
            ),
            CatalogCard(
                id: "new-music",
                kind: "bili-chart",
                backend: "bilibili",
                title: "B 站新歌热推",
                subtitle: "哔哩哔哩官方 · 新曲速递",
                badge: "哔哩哔哩",
                artworkUrl: ""
            ),
            CatalogCard(
                id: "music-rank",
                kind: "bili-chart",
                backend: "bilibili",
                title: "音乐区全站热榜",
                subtitle: "哔哩哔哩 · 音乐分区 TOP",
                badge: "哔哩哔哩",
                artworkUrl: ""
            ),
            CatalogCard(
                id: "music-region",
                kind: "bili-chart",
                backend: "bilibili",
                title: "音乐区近期热门",
                subtitle: "哔哩哔哩 · 三日精选",
                badge: "哔哩哔哩",
                artworkUrl: ""
            ),
            CatalogCard(
                id: "popular",
                kind: "bili-chart",
                backend: "bilibili",
                title: "全站热门影音",
                subtitle: "哔哩哔哩 · 实时热播",
                badge: "哔哩哔哩",
                artworkUrl: ""
            ),
            CatalogCard(
                id: "kichiku-rank",
                kind: "bili-chart",
                backend: "bilibili",
                title: "鬼畜区热门榜",
                subtitle: "哔哩哔哩 · 创意混音",
                badge: "哔哩哔哩",
                artworkUrl: ""
            ),
        ]
    }

    func fetchHome() async -> [CatalogShelf] {
        async let compTracks = fetchMusicComprehensiveRank(limit: 16)
        async let zoneTracks = fetchMusicZoneRanking(rid: 3, limit: 16)
        async let newTracks = fetchNewMusicList(limit: 16)
        let (comp, zone, fresh) = await (compTracks, zoneTracks, newTracks)

        var charts = await fetchOfficialCharts()
        if let c0 = comp.first?.artworkUrl, !c0.isEmpty, charts.indices.contains(0) {
            charts[0].artworkUrl = c0
        }
        if let c1 = fresh.first?.artworkUrl, !c1.isEmpty, charts.indices.contains(1) {
            charts[1].artworkUrl = c1
        }
        if let c2 = zone.first?.artworkUrl, !c2.isEmpty, charts.indices.contains(2) {
            charts[2].artworkUrl = c2
        }

        var shelves: [CatalogShelf] = [
            // `-toplists` 供搜索浏览页官方排行榜提取，同时主页额外放一个精选榜单卡架
            CatalogShelf(
                id: "bili-toplists",
                title: "哔哩哔哩官方榜",
                subtitle: nil,
                layout: "cards",
                items: charts,
                tracks: nil
            ),
            CatalogShelf(
                id: "bili-charts-shelf",
                title: "哔哩哔哩 · 音乐榜单",
                subtitle: "官方综合榜、新歌速递与分区热榜",
                layout: "cards",
                items: charts,
                tracks: nil
            ),
        ]
        if !comp.isEmpty {
            shelves.append(CatalogShelf(
                id: "bili-comp-tracks",
                title: "B 站音乐综合热歌",
                subtitle: "纯音频直出 · 逐字歌词同步",
                layout: "tracks",
                items: nil,
                tracks: comp
            ))
        }
        if !fresh.isEmpty {
            shelves.append(CatalogShelf(
                id: "bili-new-tracks",
                title: "B 站新歌热推",
                subtitle: "官方最新音乐发行",
                layout: "tracks",
                items: nil,
                tracks: fresh
            ))
        }
        if !zone.isEmpty {
            shelves.append(CatalogShelf(
                id: "bili-zone-tracks",
                title: "音乐区热门投稿",
                subtitle: "翻唱、现场与原创精选",
                layout: "tracks",
                items: nil,
                tracks: zone
            ))
        }
        return shelves
    }

    func fetchMusicComprehensiveRank(limit: Int = 40) async -> [TrackItem] {
        let cookie = await mergedCookieHeader()
        guard let json = try? await rawGET(
            "https://api.bilibili.com/x/centralization/interface/music/comprehensive/web/rank",
            query: [("ps", "\(min(50, limit))"), ("pn", "1")],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        let list = data["list"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { parseCentralMusicItem($0) }
    }

    func fetchNewMusicList(limit: Int = 40) async -> [TrackItem] {
        let cookie = await mergedCookieHeader()
        guard let json = try? await rawGET(
            "https://api.bilibili.com/x/centralization/interface/new/music",
            query: [("ps", "\(min(50, limit))"), ("pn", "1")],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        let list = data["list"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { parseCentralMusicItem($0) }
    }

    func fetchMusicZoneRanking(rid: Int = 3, limit: Int = 50) async -> [TrackItem] {
        let cookie = await mergedCookieHeader()
        guard let json = try? await rawGET(
            "https://api.bilibili.com/x/web-interface/ranking/v2",
            query: [("rid", "\(rid)"), ("type", "all")],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        let list = data["list"] as? [[String: Any]] else {
            return []
        }
        return list.prefix(limit).compactMap { parseArchiveVideoItem($0) }
    }

    func fetchRegionHotVideos(rid: Int = 3, limit: Int = 30) async -> [TrackItem] {
        let cookie = await mergedCookieHeader()
        guard let json = try? await rawGET(
            "https://api.bilibili.com/x/web-interface/ranking/region",
            query: [("rid", "\(rid)"), ("day", "3")],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let list = json["data"] as? [[String: Any]] else {
            return []
        }
        return list.prefix(limit).compactMap { parseArchiveVideoItem($0) }
    }

    func fetchPopularVideos(limit: Int = 30) async -> [TrackItem] {
        let cookie = await mergedCookieHeader()
        guard let json = try? await rawGET(
            "https://api.bilibili.com/x/web-interface/popular",
            query: [("ps", "\(min(50, limit))"), ("pn", "1")],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        let list = data["list"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { parseArchiveVideoItem($0) }
    }

    // MARK: - Search (Videos + UP 主, with WBI & App v2 Fallback)

    func searchCatalog(query: String, scope: SearchEntityScope = .all) async -> CatalogSearchBucket {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return CatalogSearchBucket(songs: [], playlists: [], albums: [], artists: [])
        }

        async let videoSongs = searchVideos(keyword: trimmed, page: 1)
        async let upArtists: [CatalogCard] = scope.includesArtists ? searchUpUsers(keyword: trimmed) : []
        let (songs, artists) = await (videoSongs, upArtists)
        return CatalogSearchBucket(
            songs: songs.isEmpty ? nil : songs,
            playlists: nil,
            albums: nil,
            artists: artists.isEmpty ? nil : artists
        )
    }

    func searchCatalogWithStatus(query: String, scope: SearchEntityScope = .all) async -> CatalogSearchSourceUpdate {
        let bucket = await searchCatalog(query: query, scope: scope)
        let ok = !(bucket.songs?.isEmpty ?? true) || !(bucket.artists?.isEmpty ?? true)
        return CatalogSearchSourceUpdate(
            platform: .bilibili,
            bucket: bucket,
            succeeded: ok,
            errorMessage: ok ? nil : "哔哩哔哩暂未返回搜索结果"
        )
    }

    private func searchVideos(keyword: String, page: Int = 1) async -> [TrackItem] {
        let cookie = await mergedCookieHeader()
        let encodedKw = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        let origin = "https://search.bilibili.com"
        let referer = "https://search.bilibili.com/video?keyword=\(encodedKw)"
        let params: [(String, String)] = [
            ("search_type", "video"),
            ("keyword", keyword),
            ("page", "\(page)"),
            ("platform", "pc"),
            ("web_location", "1430654"),
        ]

        // 1) 主路径：Web 搜索接口
        if let json = try? await rawGET(
            "https://api.bilibili.com/x/web-interface/search/type",
            query: params,
            cookieHeader: cookie,
            origin: origin,
            referer: referer
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        data["v_voucher"] == nil,
        let result = data["result"] as? [[String: Any]] {
            let parsed = result.compactMap { parseSearchVideoItem($0) }
            if !parsed.isEmpty { return parsed }
        }

        // 2) 备选：刷新 buvid 后走 WBI 搜索接口
        await ensureBuvidCookies(forceRefresh: true)
        if let json = try? await wbiGET(
            "https://api.bilibili.com/x/web-interface/wbi/search/type",
            params: Dictionary(uniqueKeysWithValues: params),
            origin: origin,
            referer: referer
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        data["v_voucher"] == nil,
        let result = data["result"] as? [[String: Any]] {
            let parsed = result.compactMap { parseSearchVideoItem($0) }
            if !parsed.isEmpty { return parsed }
        }

        // 3) 兜底：移动端 App 搜索接口（不触发网页端 v_voucher）
        if let json = try? await rawGET(
            "https://app.bilibili.com/x/v2/search",
            query: [
                ("keyword", keyword),
                ("pn", "\(page)"),
                ("ps", "20"),
                ("build", "74400100"),
                ("mobi_app", "iphone"),
                ("platform", "ios"),
            ],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        let items = data["item"] as? [[String: Any]] {
            return items.compactMap { parseAppSearchItem($0) }
        }

        return []
    }

    private func searchUpUsers(keyword: String) async -> [CatalogCard] {
        let cookie = await mergedCookieHeader()
        let encodedKw = keyword.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? keyword
        guard let json = try? await rawGET(
            "https://api.bilibili.com/x/web-interface/search/type",
            query: [
                ("search_type", "bili_user"),
                ("keyword", keyword),
                ("order", "fans"),
                ("page", "1"),
                ("platform", "pc"),
            ],
            cookieHeader: cookie,
            origin: "https://search.bilibili.com",
            referer: "https://search.bilibili.com/upuser?keyword=\(encodedKw)"
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any],
        let result = data["result"] as? [[String: Any]] else {
            return []
        }
        return result.prefix(10).compactMap { item -> CatalogCard? in
            let mid = Self.stringValue(item["mid"])
            let uname = Self.cleanHtmlText((item["uname"] as? String) ?? "")
            guard !mid.isEmpty, !uname.isEmpty else { return nil }
            let fans = Self.intValue(item["fans"]) ?? 0
            let videos = Self.intValue(item["videos"]) ?? 0
            let verifyType = (item["official_verify"] as? [String: Any])?["type"] as? Int
            let isVerified = (verifyType == 0 || verifyType == 1)
            // 过滤搜歌时混入的极小粉丝仿冒/个人空白号（B站未认证用户 type 为 127 或 -1），仅保留认证或高粉 UP 主
            guard isVerified || fans >= 500 || (videos >= 3 && fans >= 100) else { return nil }
            let pic = Self.normalizeImageURL((item["upic"] as? String) ?? "")
            let sub = fans >= 10_000
                ? String(format: "%.1f 万粉丝", Double(fans) / 10_000.0)
                : "\(fans) 粉丝"
            return CatalogCard(
                id: mid,
                kind: "bili-artist",
                backend: "bilibili",
                title: uname,
                subtitle: sub,
                badge: "B站 UP主",
                artworkUrl: pic
            )
        }
    }

    // MARK: - Detail Pages (Charts / Favorites / Collections / Multi-P Parts)

    func fetchCatalogDetail(kind: String, id: String, title: String = "") async throws -> CatalogDetail {
        switch kind {
        case "bili-chart":
            let tracks: [TrackItem]
            let subtitle: String
            switch id {
            case "music-comprehensive":
                tracks = await fetchMusicComprehensiveRank(limit: 50)
                subtitle = "哔哩哔哩官方 · 音乐综合热度榜"
            case "new-music":
                tracks = await fetchNewMusicList(limit: 50)
                subtitle = "哔哩哔哩官方 · 最新发行与热推"
            case "music-rank":
                tracks = await fetchMusicZoneRanking(rid: 3, limit: 60)
                subtitle = "哔哩哔哩 · 音乐分区全站热榜"
            case "music-region":
                tracks = await fetchRegionHotVideos(rid: 3, limit: 40)
                subtitle = "哔哩哔哩 · 音乐区三日热门"
            case "popular":
                tracks = await fetchPopularVideos(limit: 40)
                subtitle = "哔哩哔哩 · 全站实时热门"
            case "kichiku-rank":
                tracks = await fetchMusicZoneRanking(rid: 119, limit: 40)
                subtitle = "哔哩哔哩 · 鬼畜创意榜"
            default:
                tracks = await fetchMusicComprehensiveRank(limit: 50)
                subtitle = "哔哩哔哩音乐榜单"
            }
            return CatalogDetail(
                id: id,
                kind: kind,
                backend: "bilibili",
                title: title.isEmpty ? "哔哩哔哩榜单" : title,
                subtitle: subtitle,
                description: "",
                artworkUrl: tracks.first?.artworkUrl ?? "",
                tracks: tracks
            )

        case "bili-fav":
            return try await fetchFavoriteFolderDetail(mediaId: id, titleHint: title)

        case "bili-season":
            return try await fetchSeasonCollectionDetail(seasonId: id, titleHint: title)

        case "bili-multipart":
            return try await fetchVideoPartsOrSeasonDetail(bvid: id, titleHint: title)

        default:
            let tracks = await fetchMusicComprehensiveRank(limit: 30)
            return CatalogDetail(
                id: id,
                kind: kind,
                backend: "bilibili",
                title: title.isEmpty ? "哔哩哔哩精选" : title,
                subtitle: "哔哩哔哩",
                description: "",
                artworkUrl: tracks.first?.artworkUrl ?? "",
                tracks: tracks
            )
        }
    }

    func fetchVideoDetailJSON(bvid: String) async -> [String: Any]? {
        let cookie = await mergedCookieHeader()
        if let json = try? await rawGET(
            "https://api.bilibili.com/x/web-interface/view",
            query: [("bvid", bvid)],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any] {
            if let cid = Self.intValue(data["cid"]), cid > 0 {
                cidByBvid[bvid] = cid
            }
            return data
        }
        if let json = try? await wbiGET(
            "https://api.bilibili.com/x/web-interface/wbi/view",
            params: ["bvid": bvid]
        ),
        (json["code"] as? Int) == 0,
        let data = json["data"] as? [String: Any] {
            if let cid = Self.intValue(data["cid"]), cid > 0 {
                cidByBvid[bvid] = cid
            }
            return data
        }
        return nil
    }

    func fetchVideoPartsOrSeasonDetail(bvid: String, titleHint: String = "") async throws -> CatalogDetail {
        guard let data = await fetchVideoDetailJSON(bvid: bvid) else {
            throw URLError(.cannotLoadFromNetwork)
        }
        let mainTitle = Self.cleanHtmlText((data["title"] as? String) ?? titleHint)
        let cover = Self.normalizeImageURL((data["pic"] as? String) ?? "")
        let owner = data["owner"] as? [String: Any]
        let upName = Self.cleanHtmlText((owner?["name"] as? String) ?? "UP主")
        let upMid = Self.stringValue(owner?["mid"])
        let desc = (data["desc"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 1) 优先展开多 P 分集
        if let pages = data["pages"] as? [[String: Any]], pages.count > 1 {
            let tracks: [TrackItem] = pages.compactMap { page in
                guard let cid = Self.intValue(page["cid"]), cid > 0 else { return nil }
                let pageNum = (page["page"] as? Int) ?? 1
                let part = Self.cleanHtmlText((page["part"] as? String) ?? "P\(pageNum)")
                let dur = Double(Self.intValue(page["duration"]) ?? 0)
                return TrackItem(
                    id: "bili:\(bvid):\(cid)",
                    rawId: bvid,
                    backend: "bilibili",
                    title: "P\(pageNum) \(part)",
                    artist: upName,
                    album: mainTitle,
                    durationSec: dur,
                    artworkUrl: cover,
                    key: "bilibili:\(bvid):\(cid)",
                    artistId: upMid.isEmpty ? nil : upMid,
                    albumId: bvid,
                    trackNumber: pageNum,
                    origin: TrackOrigin(provider: "bilibili", namespace: "bvid_cid", songID: "\(bvid):\(cid)", storefront: nil),
                    bilibiliCid: cid
                )
            }
            return CatalogDetail(
                id: bvid,
                kind: "bili-multipart",
                backend: "bilibili",
                title: mainTitle,
                subtitle: "\(upName) · 共 \(tracks.count) P 分集",
                description: desc,
                artworkUrl: cover,
                tracks: tracks
            )
        }

        // 2) 其次展开 ugc_season 合集
        if let season = data["ugc_season"] as? [String: Any],
           let sections = season["sections"] as? [[String: Any]] {
            let seasonTitle = Self.cleanHtmlText((season["title"] as? String) ?? mainTitle)
            var tracks: [TrackItem] = []
            for sec in sections {
                for ep in (sec["episodes"] as? [[String: Any]] ?? []) {
                    let epBvid = (ep["bvid"] as? String) ?? ""
                    let epCid = Self.intValue(ep["cid"]) ?? 0
                    let epTitle = Self.cleanHtmlText((ep["title"] as? String) ?? "")
                    let arc = ep["arc"] as? [String: Any]
                    let epPic = Self.normalizeImageURL((arc?["pic"] as? String) ?? cover)
                    let dur = Double(Self.intValue(arc?["duration"]) ?? Self.intValue((ep["page"] as? [String: Any])?["duration"]) ?? 0)
                    guard !epBvid.isEmpty, !epTitle.isEmpty else { continue }
                    tracks.append(TrackItem(
                        id: epCid > 0 ? "bili:\(epBvid):\(epCid)" : "bili:\(epBvid)",
                        rawId: epBvid,
                        backend: "bilibili",
                        title: epTitle,
                        artist: upName,
                        album: seasonTitle,
                        durationSec: dur,
                        artworkUrl: epPic,
                        key: epCid > 0 ? "bilibili:\(epBvid):\(epCid)" : "bilibili:\(epBvid)",
                        artistId: upMid.isEmpty ? nil : upMid,
                        albumId: epBvid,
                        origin: TrackOrigin(provider: "bilibili", namespace: "bvid", songID: epBvid, storefront: nil),
                        bilibiliCid: epCid > 0 ? epCid : nil
                    ))
                }
            }
            if !tracks.isEmpty {
                return CatalogDetail(
                    id: bvid,
                    kind: "bili-multipart",
                    backend: "bilibili",
                    title: seasonTitle,
                    subtitle: "\(upName) · 合集共 \(tracks.count) 首",
                    description: desc,
                    artworkUrl: Self.normalizeImageURL((season["cover"] as? String) ?? cover),
                    tracks: tracks
                )
            }
        }

        // 3) 单集视频返回主曲目 + 相关推荐
        var tracks: [TrackItem] = []
        if let mainTrack = parseArchiveVideoItem(data) {
            tracks.append(mainTrack)
        }
        let related = await fetchRelatedVideos(bvid: bvid)
        tracks.append(contentsOf: related.prefix(15))
        return CatalogDetail(
            id: bvid,
            kind: "bili-multipart",
            backend: "bilibili",
            title: mainTitle,
            subtitle: upName,
            description: desc,
            artworkUrl: cover,
            tracks: tracks
        )
    }

    func fetchRelatedVideos(bvid: String) async -> [TrackItem] {
        let cookie = await mergedCookieHeader()
        guard let json = try? await rawGET(
            "https://api.bilibili.com/x/web-interface/archive/related",
            query: [("bvid", bvid)],
            cookieHeader: cookie
        ),
        (json["code"] as? Int) == 0,
        let list = json["data"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { parseArchiveVideoItem($0) }
    }

    // MARK: - UP 主 / Artist Profile

    func fetchArtistProfile(mid: String, nameHint: String) async throws -> ArtistProfile {
        let cleanMid = mid.trimmingCharacters(in: .whitespacesAndNewlines)
        var artistName = nameHint
        var avatar = ""
        var bio = ""
        var followersText = ""

        let cookie = await mergedCookieHeader()
        if !cleanMid.isEmpty, cleanMid.allSatisfy(\.isNumber) {
            if let cardJson = try? await rawGET(
                "https://api.bilibili.com/x/web-interface/card",
                query: [("mid", cleanMid), ("photo", "false")],
                cookieHeader: cookie
            ),
            (cardJson["code"] as? Int) == 0,
            let data = cardJson["data"] as? [String: Any] {
                if let card = data["card"] as? [String: Any] {
                    let n = Self.cleanHtmlText((card["name"] as? String) ?? "")
                    if !n.isEmpty { artistName = n }
                    avatar = Self.normalizeImageURL((card["face"] as? String) ?? "")
                    bio = (card["sign"] as? String) ?? ""
                }
                if let fans = Self.intValue(data["follower"]), fans > 0 {
                    followersText = fans >= 10_000
                        ? String(format: "%.1f 万粉丝", Double(fans) / 10_000.0)
                        : "\(fans) 粉丝"
                }
            }
        }

        // 优先拉取 UP 主空间投稿（WBI），若触发风控则回退按 UP 主名搜视频
        var topSongs: [TrackItem] = []
        if !cleanMid.isEmpty, cleanMid.allSatisfy(\.isNumber) {
            if let arcJson = try? await wbiGET(
                "https://api.bilibili.com/x/space/wbi/arc/search",
                params: ["mid": cleanMid, "ps": "30", "pn": "1", "order": "click"]
            ),
            (arcJson["code"] as? Int) == 0,
            let data = arcJson["data"] as? [String: Any],
            let list = data["list"] as? [String: Any],
            let vlist = list["vlist"] as? [[String: Any]] {
                topSongs = vlist.compactMap { parseSpaceVideoItem($0, fallbackAuthor: artistName, mid: cleanMid) }
            }
        }
        if topSongs.isEmpty && !artistName.isEmpty {
            topSongs = await searchVideos(keyword: artistName, page: 1)
        }
        if avatar.isEmpty {
            avatar = topSongs.first?.artworkUrl ?? ""
        }

        let genreText = followersText.isEmpty ? "哔哩哔哩 UP 主" : "哔哩哔哩 UP 主 · \(followersText)"
        return ArtistProfile(
            id: cleanMid.isEmpty ? artistName : cleanMid,
            backend: "bilibili",
            name: artistName.isEmpty ? "B站 UP主" : artistName,
            artworkUrl: avatar,
            originPlace: nil,
            birthDate: nil,
            genre: genreText,
            biography: bio.isEmpty ? nil : bio,
            latestRelease: nil,
            topSongs: topSongs,
            essentialAlbums: [],
            albums: [],
            singlesAndEPs: []
        )
    }

    // MARK: - Personal Account Favorites & Collections (UtopiaMusic Library API)

    func fetchAccountFavoritesSnapshot(mid rawMid: String) async throws -> (likedTracks: [TrackItem], created: [CatalogCard], collected: [CatalogCard], defaultFolderId: String?) {
        let mid = rawMid.isEmpty ? (defaults.string(forKey: midKey) ?? "") : rawMid
        guard !mid.isEmpty else {
            return ([], [], [], nil)
        }
        let cookie = await mergedCookieHeader(includeUserCookie: true)

        async let createdResp = try? rawGET(
            "https://api.bilibili.com/x/v3/fav/folder/created/list-all",
            query: [("up_mid", mid), ("platform", "web")],
            cookieHeader: cookie
        )
        async let collectedResp = try? rawGET(
            "https://api.bilibili.com/x/v3/fav/folder/collected/list",
            query: [("up_mid", mid), ("pn", "1"), ("ps", "40"), ("platform", "web")],
            cookieHeader: cookie
        )
        let (cJson, colJson) = await (createdResp, collectedResp)

        var createdCards: [CatalogCard] = []
        var defaultFolderId: String? = nil
        if let cJson, (cJson["code"] as? Int) == 0,
           let data = cJson["data"] as? [String: Any],
           let list = data["list"] as? [[String: Any]] {
            for (idx, f) in list.enumerated() {
                let fid = Self.stringValue(f["id"])
                let title = Self.cleanHtmlText((f["title"] as? String) ?? "收藏夹")
                let count = Self.intValue(f["media_count"]) ?? 0
                let cover = Self.normalizeImageURL((f["cover"] as? String) ?? "")
                guard !fid.isEmpty else { continue }
                if idx == 0 { defaultFolderId = fid }
                createdCards.append(CatalogCard(
                    id: fid,
                    kind: "bili-fav",
                    backend: "bilibili",
                    title: title,
                    subtitle: "\(count) 个视频",
                    badge: "B站收藏夹",
                    artworkUrl: cover
                ))
            }
        }

        var collectedCards: [CatalogCard] = []
        if let colJson, (colJson["code"] as? Int) == 0,
           let data = colJson["data"] as? [String: Any],
           let list = data["list"] as? [[String: Any]] {
            for f in list {
                let fid = Self.stringValue(f["id"])
                let title = Self.cleanHtmlText((f["title"] as? String) ?? "合集")
                let count = Self.intValue(f["media_count"]) ?? 0
                let cover = Self.normalizeImageURL((f["cover"] as? String) ?? "")
                let typeVal = Self.intValue(f["type"]) ?? 21
                guard !fid.isEmpty else { continue }
                let cardKind = (typeVal == 21) ? "bili-season" : "bili-fav"
                collectedCards.append(CatalogCard(
                    id: fid,
                    kind: cardKind,
                    backend: "bilibili",
                    title: title,
                    subtitle: "\(count) 个视频",
                    badge: typeVal == 21 ? "B站合集" : "收藏夹",
                    artworkUrl: cover
                ))
            }
        }

        var likedTracks: [TrackItem] = []
        if let defId = defaultFolderId,
           let detail = try? await fetchFavoriteFolderDetail(mediaId: defId, titleHint: createdCards.first?.title ?? "默认收藏夹") {
            likedTracks = detail.tracks
            if let firstCover = detail.tracks.first?.artworkUrl, !firstCover.isEmpty,
               !createdCards.isEmpty, createdCards[0].artworkUrl.isEmpty {
                createdCards[0].artworkUrl = firstCover
            }
        }
        return (likedTracks, createdCards, collectedCards, defaultFolderId)
    }

    func fetchFavoriteFolderDetail(mediaId: String, titleHint: String = "") async throws -> CatalogDetail {
        let cookie = await mergedCookieHeader(includeUserCookie: true)
        var folderTitle = titleHint.isEmpty ? "哔哩哔哩收藏夹" : titleHint
        var folderCover = ""
        var tracks: [TrackItem] = []

        for page in 1...3 {
            let json = try await rawGET(
                "https://api.bilibili.com/x/v3/fav/resource/list",
                query: [("media_id", mediaId), ("pn", "\(page)"), ("ps", "40"), ("platform", "web")],
                cookieHeader: cookie
            )
            guard (json["code"] as? Int) == 0,
                  let data = json["data"] as? [String: Any] else { break }
            if page == 1, let info = data["info"] as? [String: Any] {
                let t = Self.cleanHtmlText((info["title"] as? String) ?? "")
                if !t.isEmpty { folderTitle = t }
                folderCover = Self.normalizeImageURL((info["cover"] as? String) ?? "")
            }
            let medias = data["medias"] as? [[String: Any]] ?? []
            for m in medias {
                if let item = parseFavoriteMediaItem(m) {
                    tracks.append(item)
                }
            }
            let hasMore = (data["has_more"] as? Bool) ?? false
            if !hasMore || medias.isEmpty { break }
        }
        if folderCover.isEmpty {
            folderCover = tracks.first?.artworkUrl ?? ""
        }
        return CatalogDetail(
            id: mediaId,
            kind: "bili-fav",
            backend: "bilibili",
            title: folderTitle,
            subtitle: "哔哩哔哩收藏夹 · \(tracks.count) 首",
            description: "",
            artworkUrl: folderCover,
            tracks: tracks
        )
    }

    func fetchSeasonCollectionDetail(seasonId: String, titleHint: String = "") async throws -> CatalogDetail {
        let cookie = await mergedCookieHeader(includeUserCookie: true)
        let json = try await rawGET(
            "https://api.bilibili.com/x/space/fav/season/list",
            query: [("season_id", seasonId), ("pn", "1"), ("ps", "60")],
            cookieHeader: cookie
        )
        guard (json["code"] as? Int) == 0,
              let data = json["data"] as? [String: Any] else {
            throw URLError(.cannotLoadFromNetwork)
        }
        let info = data["info"] as? [String: Any]
        let title = Self.cleanHtmlText((info?["title"] as? String) ?? titleHint)
        let cover = Self.normalizeImageURL((info?["cover"] as? String) ?? "")
        let medias = data["medias"] as? [[String: Any]] ?? []
        let tracks = medias.compactMap { parseFavoriteMediaItem($0) }
        return CatalogDetail(
            id: seasonId,
            kind: "bili-season",
            backend: "bilibili",
            title: title.isEmpty ? "哔哩哔哩合集" : title,
            subtitle: "哔哩哔哩合集 · \(tracks.count) 首",
            description: "",
            artworkUrl: cover.isEmpty ? (tracks.first?.artworkUrl ?? "") : cover,
            tracks: tracks
        )
    }

    // MARK: - DASH Pure Audio Stream Resolution (UtopiaMusic AudioStreamApi)

    func resolveStream(
        bvid rawBvid: String,
        cid explicitCid: Int? = nil,
        quality: BilibiliQuality = .high192k
    ) async -> DirectStream? {
        let bvid = rawBvid
            .replacingOccurrences(of: #"^(?:bili:|bilibili:)"#, with: "", options: [.regularExpression, .caseInsensitive])
            .split(separator: ":")
            .first.map(String.init) ?? rawBvid
        guard !bvid.isEmpty else { return nil }

        var cid = explicitCid ?? cidByBvid[bvid] ?? 0
        if cid <= 0 {
            if let detail = await fetchVideoDetailJSON(bvid: bvid),
               let resolvedCid = Self.intValue(detail["cid"]), resolvedCid > 0 {
                cid = resolvedCid
            }
        }
        guard cid > 0 else { return nil }

        let params: [String: String] = [
            "bvid": bvid,
            "cid": "\(cid)",
            "qn": "16",
            "fnval": "4048",
            "fnver": "0",
            "fourk": "0",
        ]

        var payload: [String: Any]? = nil
        if let json = try? await wbiGET("https://api.bilibili.com/x/player/wbi/playurl", params: params),
           (json["code"] as? Int) == 0,
           let d = json["data"] as? [String: Any] {
            payload = d
        }
        if payload == nil {
            let cookie = await mergedCookieHeader()
            if let json = try? await rawGET(
                "https://api.bilibili.com/x/player/playurl",
                query: params.map { ($0.key, $0.value) },
                cookieHeader: cookie
            ),
            (json["code"] as? Int) == 0,
            let d = json["data"] as? [String: Any] {
                payload = d
            }
        }

        guard let dash = payload?["dash"] as? [String: Any] else { return nil }

        var candidates: [[String: Any]] = []
        if let audios = dash["audio"] as? [[String: Any]] {
            candidates.append(contentsOf: audios)
        }
        if let dolby = dash["dolby"] as? [String: Any],
           let dolbyAudios = dolby["audio"] as? [[String: Any]] {
            candidates.append(contentsOf: dolbyAudios)
        }
        if let flac = dash["flac"] as? [String: Any] {
            if let flacAudio = flac["audio"] as? [String: Any] {
                candidates.append(flacAudio)
            } else if let flacList = flac["audio"] as? [[String: Any]] {
                candidates.append(contentsOf: flacList)
            }
        }
        guard !candidates.isEmpty else { return nil }

        let preferredScore = Self.qualityScore(for: quality.dashAudioId)
        let eligible = candidates.filter { item in
            let id = Self.intValue(item["id"]) ?? 30216
            return Self.qualityScore(for: id) <= preferredScore
        }
        let chosen: [String: Any]
        if !eligible.isEmpty {
            chosen = eligible.sorted {
                Self.qualityScore(for: Self.intValue($0["id"]) ?? 0) > Self.qualityScore(for: Self.intValue($1["id"]) ?? 0)
            }.first!
        } else {
            chosen = candidates.sorted {
                Self.qualityScore(for: Self.intValue($0["id"]) ?? 0) < Self.qualityScore(for: Self.intValue($1["id"]) ?? 0)
            }.first!
        }

        let rawPrimary = ((chosen["baseUrl"] as? String) ?? (chosen["base_url"] as? String) ?? "")
            .replacingOccurrences(of: "http://", with: "https://", options: [.anchored, .caseInsensitive])
        guard let primaryURL = URL(string: rawPrimary) else { return nil }

        var backups: [URL] = []
        for listKey in ["backupUrl", "backup_url"] {
            if let arr = chosen[listKey] as? [String] {
                for s in arr {
                    let https = s.replacingOccurrences(of: "http://", with: "https://", options: [.anchored, .caseInsensitive])
                    if let u = URL(string: https), u != primaryURL, !backups.contains(u) {
                        backups.append(u)
                    }
                }
            }
        }

        let audioId = Self.intValue(chosen["id"]) ?? 30232
        let bandwidth = Self.intValue(chosen["bandwidth"]) ?? 132_000
        let isFlac = (audioId == 30251)
        let ext = isFlac ? "flac" : "m4a"
        let mime = isFlac ? "audio/flac" : "audio/mp4"
        let label: String
        switch audioId {
        case 30251: label = "B站 Hi-Res"
        case 30250: label = "B站 杜比"
        case 30280: label = "B站 192k"
        case 30232: label = "B站 132k"
        default: label = "B站 64k"
        }

        let cookieHeader = await mergedCookieHeader()
        var headers: [String: String] = [
            "User-Agent": Self.defaultUA,
            "Referer": Self.referer,
        ]
        if !cookieHeader.isEmpty {
            headers["Cookie"] = cookieHeader
        }
        return DirectStream(
            url: primaryURL,
            backupUrls: backups,
            ext: ext,
            mimeType: mime,
            qualityLabel: label,
            bitrateKbps: max(64, Int(round(Double(bandwidth) / 1000.0))),
            isTrial: false,
            headers: headers,
            expectedSizeBytes: nil
        )
    }

    private static func qualityScore(for dashId: Int) -> Int {
        switch dashId {
        case 30251: return 5 // Hi-Res FLAC
        case 30250: return 4 // Dolby Atmos
        case 30280: return 3 // 192K
        case 30232: return 2 // 132K
        case 30216: return 1 // 64K
        default: return 2
        }
    }

    // MARK: - Smart Title Normalization for Syllable Lyrics Matching

    /// 清洗 B 站视频标题中的标签与后缀（如 `【Hi-Res】周杰伦 - 晴天 (官方MV)`），提升跨平台逐字歌词匹配率
    nonisolated static func cleanedLyricQuery(title: String, artist: String) -> (title: String, artist: String) {
        var cleaned = title
        // 去掉常见括号标签：【...】、[...]、（官方MV/Live/Hi-Res/4K/纯享/翻唱...）
        cleaned = cleaned.replacingOccurrences(of: #"【[^】]*】"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: #"「[^」]*」"#, with: " ", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(
            of: #"[（(]\s*(?:官方|正式|完整|高清|无损|纯享|现场|MV|Official|Hi-?Res|4K|60fps|FLAC|Cover|翻唱)[^）)]*[）)]"#,
            with: " ",
            options: [.regularExpression, .caseInsensitive]
        )
        cleaned = cleaned.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 若标题形如「歌手 - 歌名」或「歌名 - 歌手」，保留拆出的曲名与艺人线索
        let separators = [" - ", " — ", " | ", "／"]
        for sep in separators {
            let parts = cleaned.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if parts.count == 2 {
                // 若其中一段像歌手名且另一段是歌名，优先返回较干净的歌名与歌手
                let first = parts[0]
                let second = parts[1]
                if first.count <= 10 && second.count >= 2 && !first.contains("《") {
                    return (second.replacingOccurrences(of: "《", with: "").replacingOccurrences(of: "》", with: ""), first)
                }
                return (first.replacingOccurrences(of: "《", with: "").replacingOccurrences(of: "》", with: ""), second)
            }
        }
        let strippedQuotes = cleaned
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (strippedQuotes.isEmpty ? title : strippedQuotes, artist)
    }

    // MARK: - Parsers

    private func parseCentralMusicItem(_ item: [String: Any]) -> TrackItem? {
        let related = item["related_archive"] as? [String: Any]
        let bvid = ((item["bvid"] as? String) ?? (related?["bvid"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bvid.isEmpty else { return nil }
        let cid = Self.intValue(item["cid"]) ?? Self.intValue(related?["cid"]) ?? 0
        if cid > 0 { cidByBvid[bvid] = cid }
        let title = Self.cleanHtmlText((item["music_title"] as? String) ?? (related?["title"] as? String) ?? "")
        guard !title.isEmpty else { return nil }
        let author = Self.cleanHtmlText((item["author"] as? String) ?? (related?["username"] as? String) ?? "哔哩哔哩")
        let album = Self.cleanHtmlText((item["album"] as? String) ?? "")
        let cover = Self.normalizeImageURL((item["cover"] as? String) ?? (related?["cover"] as? String) ?? "")
        let dur = Double(Self.intValue(related?["duration"]) ?? 0)
        let uid = Self.stringValue(related?["uid"])
        return TrackItem(
            id: "bili:\(bvid)",
            rawId: bvid,
            backend: "bilibili",
            title: title,
            artist: author,
            album: album,
            durationSec: dur,
            artworkUrl: cover,
            key: "bilibili:\(bvid)",
            artistId: uid.isEmpty ? nil : uid,
            albumId: bvid,
            origin: TrackOrigin(provider: "bilibili", namespace: "bvid", songID: bvid, storefront: nil),
            bilibiliCid: cid > 0 ? cid : nil
        )
    }

    private func parseArchiveVideoItem(_ item: [String: Any]) -> TrackItem? {
        let bvid = ((item["bvid"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bvid.isEmpty else { return nil }
        let cid = Self.intValue(item["cid"]) ?? 0
        if cid > 0 { cidByBvid[bvid] = cid }
        let title = Self.cleanHtmlText((item["title"] as? String) ?? "")
        guard !title.isEmpty else { return nil }
        let owner = item["owner"] as? [String: Any]
        let author = Self.cleanHtmlText((owner?["name"] as? String) ?? (item["author"] as? String) ?? "UP主")
        let mid = Self.stringValue(owner?["mid"] ?? item["mid"])
        let cover = Self.normalizeImageURL((item["pic"] as? String) ?? "")
        let dur = Self.parseDuration(item["duration"])
        let tname = (item["tname"] as? String) ?? "哔哩哔哩"
        return TrackItem(
            id: "bili:\(bvid)",
            rawId: bvid,
            backend: "bilibili",
            title: title,
            artist: author,
            album: tname,
            durationSec: dur,
            artworkUrl: cover,
            key: "bilibili:\(bvid)",
            artistId: mid.isEmpty ? nil : mid,
            albumId: bvid,
            origin: TrackOrigin(provider: "bilibili", namespace: "bvid", songID: bvid, storefront: nil),
            bilibiliCid: cid > 0 ? cid : nil
        )
    }

    private func parseSearchVideoItem(_ item: [String: Any]) -> TrackItem? {
        let bvid = ((item["bvid"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bvid.isEmpty else { return nil }
        let title = Self.cleanHtmlText((item["title"] as? String) ?? "")
        guard !title.isEmpty else { return nil }
        let author = Self.cleanHtmlText((item["author"] as? String) ?? "UP主")
        let mid = Self.stringValue(item["mid"])
        let cover = Self.normalizeImageURL((item["pic"] as? String) ?? "")
        let dur = Self.parseDuration(item["duration"])
        let typename = (item["typename"] as? String) ?? "哔哩哔哩"
        return TrackItem(
            id: "bili:\(bvid)",
            rawId: bvid,
            backend: "bilibili",
            title: title,
            artist: author,
            album: typename,
            durationSec: dur,
            artworkUrl: cover,
            key: "bilibili:\(bvid)",
            artistId: mid.isEmpty ? nil : mid,
            albumId: bvid,
            origin: TrackOrigin(provider: "bilibili", namespace: "bvid", songID: bvid, storefront: nil)
        )
    }

    private func parseAppSearchItem(_ item: [String: Any]) -> TrackItem? {
        guard (item["goto"] as? String) == "av" else { return nil }
        let uri = (item["uri"] as? String) ?? ""
        let bvid = ((item["bvid"] as? String) ?? Self.extractBvid(from: uri) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = Self.cleanHtmlText((item["title"] as? String) ?? "")
        guard !bvid.isEmpty, !title.isEmpty else { return nil }
        let author = Self.cleanHtmlText((item["author"] as? String) ?? "UP主")
        let cover = Self.normalizeImageURL((item["cover"] as? String) ?? "")
        let dur = Self.parseDuration(item["duration"])
        return TrackItem(
            id: "bili:\(bvid)",
            rawId: bvid,
            backend: "bilibili",
            title: title,
            artist: author,
            album: "哔哩哔哩",
            durationSec: dur,
            artworkUrl: cover,
            key: "bilibili:\(bvid)",
            albumId: bvid,
            origin: TrackOrigin(provider: "bilibili", namespace: "bvid", songID: bvid, storefront: nil)
        )
    }

    private func parseSpaceVideoItem(_ item: [String: Any], fallbackAuthor: String, mid: String) -> TrackItem? {
        let bvid = ((item["bvid"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = Self.cleanHtmlText((item["title"] as? String) ?? "")
        guard !bvid.isEmpty, !title.isEmpty else { return nil }
        let author = Self.cleanHtmlText((item["author"] as? String) ?? fallbackAuthor)
        let cover = Self.normalizeImageURL((item["pic"] as? String) ?? "")
        let dur = Self.parseDuration(item["length"])
        return TrackItem(
            id: "bili:\(bvid)",
            rawId: bvid,
            backend: "bilibili",
            title: title,
            artist: author,
            album: "哔哩哔哩",
            durationSec: dur,
            artworkUrl: cover,
            key: "bilibili:\(bvid)",
            artistId: mid.isEmpty ? nil : mid,
            albumId: bvid,
            origin: TrackOrigin(provider: "bilibili", namespace: "bvid", songID: bvid, storefront: nil)
        )
    }

    private func parseFavoriteMediaItem(_ item: [String: Any]) -> TrackItem? {
        let bvid = ((item["bvid"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let title = Self.cleanHtmlText((item["title"] as? String) ?? "")
        guard !bvid.isEmpty, !title.isEmpty, title != "已失效视频" else { return nil }
        let upper = item["upper"] as? [String: Any]
        let author = Self.cleanHtmlText((upper?["name"] as? String) ?? "UP主")
        let mid = Self.stringValue(upper?["mid"])
        let cover = Self.normalizeImageURL((item["cover"] as? String) ?? "")
        let dur = Self.parseDuration(item["duration"])
        let pageCount = Self.intValue(item["page"]) ?? 1
        return TrackItem(
            id: "bili:\(bvid)",
            rawId: bvid,
            backend: "bilibili",
            title: title,
            artist: author,
            album: pageCount > 1 ? "多 P 合集 (\(pageCount)P)" : "哔哩哔哩收藏",
            durationSec: dur,
            artworkUrl: cover,
            key: "bilibili:\(bvid)",
            artistId: mid.isEmpty ? nil : mid,
            albumId: bvid,
            origin: TrackOrigin(provider: "bilibili", namespace: "bvid", songID: bvid, storefront: nil)
        )
    }

    // MARK: - Formatting Helpers

    private static func buildURL(_ base: String, query: [(String, String)]) -> URL? {
        guard var comps = URLComponents(string: base) else { return nil }
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        return comps.url
    }

    static func normalizeImageURL(_ raw: String) -> String {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("//") { return "https:\(t)" }
        if t.hasPrefix("http://") { return "https://" + t.dropFirst("http://".count) }
        return t
    }

    static func cleanHtmlText(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
        let replacements: [(String, String)] = [
            ("&amp;", "&"),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&quot;", "\""),
            ("&#39;", "'"),
            ("&apos;", "'"),
            ("&nbsp;", " "),
        ]
        for (k, v) in replacements {
            s = s.replacingOccurrences(of: k, with: v)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseDuration(_ raw: Any?) -> Double {
        if let n = raw as? Int { return Double(max(0, n)) }
        if let n = raw as? Double { return max(0, n) }
        if let s = raw as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            if let direct = Double(trimmed) { return max(0, direct) }
            let parts = trimmed.split(separator: ":").compactMap { Double($0) }
            if parts.count == 2 { return parts[0] * 60 + parts[1] }
            if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        }
        return 0
    }

    private static func extractBvid(from text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"BV[0-9A-Za-z]{10}"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let m = regex.firstMatch(in: text, range: range),
              let r = Range(m.range, in: text) else { return nil }
        return String(text[r])
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let i = raw as? Int { return i }
        if let i64 = raw as? Int64 { return Int(i64) }
        if let s = raw as? String { return Int(s) }
        return nil
    }

    private static func stringValue(_ raw: Any?) -> String {
        if let s = raw as? String { return s }
        if let i = raw as? Int64 { return "\(i)" }
        if let i = raw as? Int { return "\(i)" }
        return ""
    }

    private static func renderQRCodeDataURL(_ content: String) -> String? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        guard let cg = context.createCGImage(scaled, from: scaled.extent),
              let png = UIImage(cgImage: cg).pngData() else { return nil }
        return "data:image/png;base64,\(png.base64EncodedString())"
    }
}
