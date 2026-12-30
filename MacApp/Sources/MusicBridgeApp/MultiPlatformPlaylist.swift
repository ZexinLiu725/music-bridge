import Foundation

/// Playlist parsers for QQ Music and Kugou, producing the same
/// PlaylistSelection the NetEase parser produces so everything downstream
/// (catalog matching, the download queue, device import) stays unchanged.
/// Both endpoints were verified anonymously: QQ returns the full track
/// list as JSON; Kugou embeds its list in the playlist page HTML.
extension PlaylistSelection {

    // MARK: QQ Music

    static func qq(url: String) async throws -> PlaylistSelection {
        guard PlaylistSource.identify(url) == .qq, let input = PlaylistSource.extractURL(url) else {
            throw PlaylistLibraryError.invalidPlaylist
        }
        let playlistIDPatterns = [
            "/playlist/(\\d+)", "/playsquare/(\\d+)",
            "[?&]disstid=(\\d+)", "[?&]tid=(\\d+)",
            "taoge\\.html[^#]*[?&]id=(\\d+)",
            "playlist\\.html[^#]*[?&]id=(\\d+)"
        ]
        let albumMidPatterns = [
            "/albumDetail/([A-Za-z0-9]+)",
            "[?&]albummid=([A-Za-z0-9]+)"
        ]
        let songMidPatterns = [
            "/songDetail/([A-Za-z0-9]+)",
            "[?&]songmid=([A-Za-z0-9]+)"
        ]
        let songIDPatterns = [
            "[?&]songid=(\\d+)"
        ]

        var inspectedURL = input.absoluteString
        var inspectedHTML = ""

        func resolveKind(from text: String) -> (kind: String, value: String)? {
            if let v = firstMatch(in: text, patterns: albumMidPatterns) { return ("albumMid", v) }
            if let v = firstMatch(in: text, patterns: songMidPatterns) { return ("songMid", v) }
            if let v = firstMatch(in: text, patterns: songIDPatterns) { return ("songID", v) }
            if let v = firstMatch(in: text, patterns: playlistIDPatterns) { return ("playlist", v) }
            if let v = firstMatch(in: text, patterns: ["[?&]id=(\\d{5,})"]) { return ("playlist", v) }
            return nil
        }

        var target = resolveKind(from: inspectedURL)
        if target == nil {
            // Short share links like https://c6.y.qq.com/base/fcgi-bin/u?__=...
            // redirect to the canonical playlist / album / song URL or carry IDs in HTML.
            var resolveRequest = URLRequest(url: input)
            resolveRequest.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
            resolveRequest.timeoutInterval = 15
            let bodyData: Data
            let resolveResponse: URLResponse
            do {
                (bodyData, resolveResponse) = try await URLSession.shared.data(for: resolveRequest)
            } catch {
                throw PlaylistLibraryError.apiUnavailable("QQ 短链展开超时或网络异常")
            }
            if let finalURL = resolveResponse.url?.absoluteString {
                inspectedURL = finalURL
                target = resolveKind(from: finalURL)
            }
            if target == nil, let html = String(data: bodyData, encoding: .utf8) {
                inspectedHTML = html.replacingOccurrences(of: "\\/", with: "/")
                target = resolveKind(from: inspectedHTML)
                if target == nil {
                    if let v = firstMatch(in: inspectedHTML, patterns: ["\"albummid\"\\s*:\\s*\"([A-Za-z0-9]+)\"", "\"albumMid\"\\s*:\\s*\"([A-Za-z0-9]+)\""]) {
                        target = ("albumMid", v)
                    } else if let v = firstMatch(in: inspectedHTML, patterns: ["\"songmid\"\\s*:\\s*\"([A-Za-z0-9]+)\"", "\"songMid\"\\s*:\\s*\"([A-Za-z0-9]+)\""]) {
                        target = ("songMid", v)
                    } else if let v = firstMatch(in: inspectedHTML, patterns: ["\"disstid\"\\s*:\\s*\"?(\\d+)\"?", "\"tid\"\\s*:\\s*\"?(\\d+)\"?", "\"id\"\\s*:\\s*\"?(\\d{7,})\"?"]) {
                        target = ("playlist", v)
                    }
                }
            }
        }

        guard let target, !target.value.isEmpty else {
            throw PlaylistLibraryError.invalidPlaylist
        }

        switch target.kind {
        case "songMid":
            if target.value.allSatisfy(\.isNumber), let num = Int64(target.value) {
                return try await qqSongViaMusicU(songMid: nil, songID: num)
            }
            return try await qqSongViaMusicU(songMid: target.value, songID: 0)
        case "songID":
            guard let num = Int64(target.value) else { throw PlaylistLibraryError.invalidPlaylist }
            return try await qqSongViaMusicU(songMid: nil, songID: num)
        case "albumMid":
            return try await qqAlbumViaMusicU(albumMid: target.value)
        default:
            return try await qqPlaylist(disstid: target.value)
        }
    }

    private static func qqPlaylist(disstid: String) async throws -> PlaylistSelection {
        var primaryError: Error?
        do {
            return try await qqViaMusicU(disstid: disstid)
        } catch {
            primaryError = error
        }

        // Fallback: legacy c.y.qq.com fcg_ucc endpoint.
        var components = URLComponents(string: "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg")!
        components.queryItems = [
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "json", value: "1"),
            URLQueryItem(name: "utf8", value: "1"),
            URLQueryItem(name: "onlysong", value: "0"),
            URLQueryItem(name: "disstid", value: disstid),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "g_tk", value: "5381"),
            URLQueryItem(name: "loginUin", value: "0"),
            URLQueryItem(name: "hostUin", value: "0"),
            URLQueryItem(name: "inCharset", value: "utf8"),
            URLQueryItem(name: "outCharset", value: "utf-8"),
            URLQueryItem(name: "notice", value: "0"),
            URLQueryItem(name: "platform", value: "yqq"),
            URLQueryItem(name: "needNewCode", value: "0")
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("https://y.qq.com/n/ryqq/playlist/\(disstid)", forHTTPHeaderField: "Referer")
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 25
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw PlaylistLibraryError.apiUnavailable("QQ 歌单接口网络请求失败")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PlaylistLibraryError.apiUnavailable("QQ 歌单接口 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cdlist = root["cdlist"] as? [[String: Any]], let cd = cdlist.first,
              let name = cd["dissname"] as? String, !name.isEmpty else {
            if let primaryError = primaryError as? PlaylistLibraryError { throw primaryError }
            throw PlaylistLibraryError.emptyPlaylist
        }
        guard let songlist = cd["songlist"] as? [[String: Any]], !songlist.isEmpty else {
            throw PlaylistLibraryError.emptyPlaylist
        }
        let tracks: [PlaylistSong] = songlist.compactMap { song in
            guard let title = (song["songname"] as? String) ?? (song["name"] as? String), !title.isEmpty else { return nil }
            let mid = (song["songmid"] as? String) ?? (song["mid"] as? String)
            let singers = (song["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
            let interval = (song["interval"] as? NSNumber)?.intValue
            return PlaylistSong(title: title, artist: singers.joined(separator: " & "),
                                durationMs: interval.map { $0 * 1000 }, platformID: mid)
        }
        guard !tracks.isEmpty else { throw PlaylistLibraryError.emptyPlaylist }
        let cover = (cd["logo"] as? String)
            .map { $0.replacingOccurrences(of: "http://", with: "https://") }
            .flatMap(URL.init(string:)) ?? URL(string: "https://y.qq.com")!
        return PlaylistSelection(id: disstid, name: name,
                                 sourceURL: URL(string: "https://y.qq.com/n/ryqq/playlist/\(disstid)")!,
                                 coverURL: cover, tracks: tracks, sourceTrackCount: tracks.count)
    }

    private static func qqMusicURequest(body: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: "https://u.y.qq.com/cgi-bin/musicu.fcg")!)
        req.httpMethod = "POST"
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("https://y.qq.com/", forHTTPHeaderField: "Referer")
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 25
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw PlaylistLibraryError.apiUnavailable("QQ 接口连接失败")
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw PlaylistLibraryError.apiUnavailable("QQ 接口返回 HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let req0 = root["req_0"] as? [String: Any],
              let payload = req0["data"] as? [String: Any] else {
            throw PlaylistLibraryError.apiUnavailable("QQ 接口返回格式异常")
        }
        return payload
    }

    private static func qqSongViaMusicU(songMid: String?, songID: Int64) async throws -> PlaylistSelection {
        var param: [String: Any] = ["song_id": songID]
        if let songMid, !songMid.isEmpty { param["song_mid"] = songMid }
        let payload = try await qqMusicURequest(body: [
            "req_0": [
                "module": "music.pf_song_detail_svr",
                "method": "get_song_detail_yqq",
                "param": param
            ]
        ])
        guard let trackInfo = payload["track_info"] as? [String: Any],
              let title = (trackInfo["name"] as? String) ?? (trackInfo["title"] as? String), !title.isEmpty else {
            throw PlaylistLibraryError.emptyPlaylist
        }
        let singers = (trackInfo["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        let interval = (trackInfo["interval"] as? NSNumber)?.intValue
        let mid = (trackInfo["mid"] as? String) ?? songMid ?? ""
        let numericID = (trackInfo["id"] as? NSNumber)?.stringValue ?? (songID > 0 ? String(songID) : "0")
        let albumInfo = trackInfo["album"] as? [String: Any]
        let pmid = (albumInfo?["pmid"] as? String) ?? (albumInfo?["mid"] as? String) ?? ""
        let cover = (!pmid.isEmpty ? URL(string: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(pmid).jpg") : nil)
            ?? URL(string: "https://y.qq.com")!
        let song = PlaylistSong(title: title, artist: singers.joined(separator: " & "),
                                durationMs: interval.map { $0 * 1000 }, platformID: mid.isEmpty ? nil : mid)
        let canonicalURL = URL(string: "https://y.qq.com/n/ryqq/songDetail/\(mid.isEmpty ? numericID : mid)")!
        return PlaylistSelection(id: numericID.allSatisfy(\.isNumber) && !numericID.isEmpty ? numericID : "0",
                                 name: title, sourceURL: canonicalURL,
                                 coverURL: cover, tracks: [song], sourceTrackCount: 1)
    }

    private static func qqAlbumViaMusicU(albumMid: String) async throws -> PlaylistSelection {
        let pageSize = 50
        var offset = 0
        var totalExpected = 0
        var albumTitle = ""
        var albumNumericID = "0"
        var coverURL = URL(string: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(albumMid).jpg") ?? URL(string: "https://y.qq.com")!
        var collected: [PlaylistSong] = []
        var seen = Set<String>()

        for _ in 0..<20 {
            try Task.checkCancellation()
            let payload = try await qqMusicURequest(body: [
                "req_0": [
                    "module": "music.musichallAlbum.AlbumSongList",
                    "method": "GetAlbumSongList",
                    "param": ["albumMid": albumMid, "begin": offset, "num": pageSize, "order": 2]
                ]
            ])
            let songList = payload["songList"] as? [[String: Any]] ?? []
            if offset == 0 {
                totalExpected = (payload["totalNum"] as? Int) ?? songList.count
            }
            if songList.isEmpty { break }
            var added = 0
            for item in songList {
                guard let info = item["songInfo"] as? [String: Any],
                      let title = (info["name"] as? String) ?? (info["title"] as? String), !title.isEmpty else { continue }
                if albumTitle.isEmpty, let alb = info["album"] as? [String: Any] {
                    albumTitle = (alb["name"] as? String) ?? ""
                    if let aid = (alb["id"] as? NSNumber)?.stringValue, !aid.isEmpty { albumNumericID = aid }
                    if let pmid = (alb["pmid"] as? String), !pmid.isEmpty,
                       let u = URL(string: "https://y.gtimg.cn/music/photo_new/T002R500x500M000\(pmid).jpg") {
                        coverURL = u
                    }
                }
                let mid = info["mid"] as? String
                let singers = (info["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
                let interval = (info["interval"] as? NSNumber)?.intValue
                let key = mid ?? "\(title)#\(singers.joined(separator: ","))"
                guard seen.insert(key).inserted else { continue }
                collected.append(PlaylistSong(title: title, artist: singers.joined(separator: " & "),
                                              album: albumTitle.isEmpty ? nil : albumTitle,
                                              durationMs: interval.map { $0 * 1000 }, platformID: mid))
                added += 1
            }
            offset += songList.count
            if offset >= totalExpected || added == 0 { break }
        }
        guard !collected.isEmpty else { throw PlaylistLibraryError.emptyPlaylist }
        return PlaylistSelection(id: albumNumericID, name: albumTitle.isEmpty ? "QQ 音乐专辑" : albumTitle,
                                 sourceURL: URL(string: "https://y.qq.com/n/ryqq/albumDetail/\(albumMid)")!,
                                 coverURL: coverURL, tracks: collected, sourceTrackCount: max(collected.count, totalExpected))
    }

    private static func qqViaMusicU(disstid: String) async throws -> PlaylistSelection {
        guard let numericID = Int64(disstid) else { throw PlaylistLibraryError.invalidPlaylist }
        let pageSize = 200
        var offset = 0
        var totalExpected = 0
        var playlistTitle = ""
        var coverURL = URL(string: "https://y.qq.com")!
        var collected: [PlaylistSong] = []
        var seen = Set<String>()

        for _ in 0..<25 {
            try Task.checkCancellation()
            let payload = try await qqMusicURequest(body: [
                "req_0": [
                    "module": "music.srfDissInfo.aiDissInfo",
                    "method": "uniform_get_Dissinfo",
                    "param": [
                        "disstid": numericID,
                        "userinfo": 1,
                        "tag": 1,
                        "song_begin": offset,
                        "song_num": pageSize
                    ]
                ]
            ])
            guard let songlist = payload["songlist"] as? [[String: Any]] else {
                throw PlaylistLibraryError.apiUnavailable("QQ 歌单数据缺失")
            }
            if offset == 0 {
                let dirinfo = payload["dirinfo"] as? [String: Any]
                playlistTitle = (dirinfo?["title"] as? String) ?? ""
                if let pic = (dirinfo?["picurl"] as? String) ?? (dirinfo?["logo"] as? String),
                   let u = URL(string: pic.replacingOccurrences(of: "http://", with: "https://")) {
                    coverURL = u
                }
                totalExpected = (payload["total_song_num"] as? Int) ?? (dirinfo?["songnum"] as? Int) ?? songlist.count
            }
            if songlist.isEmpty { break }
            var addedThisPage = 0
            for song in songlist {
                guard let title = (song["name"] as? String) ?? (song["title"] as? String) ?? (song["songname"] as? String),
                      !title.isEmpty else { continue }
                let mid = (song["mid"] as? String) ?? (song["songmid"] as? String)
                let singers = (song["singer"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
                let interval = (song["interval"] as? NSNumber)?.intValue
                let key = mid ?? "\(title)#\(singers.joined(separator: ","))"
                guard seen.insert(key).inserted else { continue }
                collected.append(PlaylistSong(title: title, artist: singers.joined(separator: " & "),
                                              durationMs: interval.map { $0 * 1000 }, platformID: mid))
                addedThisPage += 1
            }
            offset += songlist.count
            if offset >= totalExpected || addedThisPage == 0 { break }
        }
        guard !playlistTitle.isEmpty, !collected.isEmpty else { throw PlaylistLibraryError.emptyPlaylist }
        return PlaylistSelection(id: disstid, name: playlistTitle,
                                 sourceURL: URL(string: "https://y.qq.com/n/ryqq/playlist/\(disstid)")!,
                                 coverURL: coverURL, tracks: collected, sourceTrackCount: max(collected.count, totalExpected))
    }

    // MARK: Kugou

    static func kugou(url: String) async throws -> PlaylistSelection {
        guard PlaylistSource.identify(url) == .kugou, let input = PlaylistSource.extractURL(url) else {
            throw PlaylistLibraryError.invalidPlaylist
        }
        let raw = input.absoluteString
        guard let specialID = firstMatch(in: raw, patterns: ["collection_3_(\\d+)", "special/single/(\\d+)"]),
              !specialID.isEmpty else { throw PlaylistLibraryError.invalidPlaylist }
        // The share URL itself is a working playlist page; only rebuild the
        // canonical address when the pasted link is some other Kugou form.
        let pageURL = raw.contains("collection_") ? input
            : URL(string: "https://www.kugou.com/yy/special/single/collection_3_\(specialID)_1_0.html")!
        var request = URLRequest(url: pageURL)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 25
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else {
            throw PlaylistLibraryError.invalidPlaylist
        }
        // Each row: <a title="歌手 - 歌名" ... data="HASH|album_id">
        let rowPattern = "title=\"([^\"]+)\"[^>]*data=\"([A-F0-9]{32})\\|([0-9]+)\""
        guard let regex = try? NSRegularExpression(pattern: rowPattern) else {
            throw PlaylistLibraryError.invalidPlaylist
        }
        let range = NSRange(html.startIndex..., in: html)
        var tracks: [PlaylistSong] = []
        var seen = Set<String>()
        for match in regex.matches(in: html, range: range) {
            guard let titleRange = Range(match.range(at: 1), in: html),
                  let hashRange = Range(match.range(at: 2), in: html) else { continue }
            let combined = unescapeHTML(String(html[titleRange]))
            let hash = String(html[hashRange])
            guard seen.insert(hash).inserted else { continue }
            // Kugou writes "歌手 - 歌名" (artist first), the reverse of the
            // "title - artist" export format used elsewhere in the app.
            let artist: String
            let title: String
            if let separator = combined.range(of: " - ") {
                artist = String(combined[..<separator.lowerBound]).trimmingCharacters(in: .whitespaces)
                title = String(combined[separator.upperBound...]).trimmingCharacters(in: .whitespaces)
            } else {
                artist = ""
                title = combined
            }
            guard !title.isEmpty else { continue }
            tracks.append(PlaylistSong(title: title, artist: artist, platformID: hash))
        }
        guard !tracks.isEmpty else { throw PlaylistLibraryError.incompletePlaylist }
        let name = firstMatch(in: html, patterns: ["名称：</span>([^<]+)"])
            .map { unescapeHTML($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            ?? "酷狗歌单"
        return PlaylistSelection(id: specialID, name: name.isEmpty ? "酷狗歌单" : name,
                                 sourceURL: URL(string: "https://www.kugou.com/yy/special/single/collection_3_\(specialID)_1_0.html")!,
                                 coverURL: URL(string: "https://www.kugou.com")!,
                                 tracks: tracks, sourceTrackCount: tracks.count)
    }

    // MARK: Helpers

    private static func firstMatch(in text: String, patterns: [String]) -> String? {
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(text.startIndex..., in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let group = Range(match.range(at: 1), in: text) {
                return String(text[group])
            }
        }
        return nil
    }

    private static func unescapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}
