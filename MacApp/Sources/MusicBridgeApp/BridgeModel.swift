import AppKit
import AVFoundation
import CryptoKit
import SwiftUI

enum PlaylistSource: Equatable {
    case apple, netease, qq, kugou

    /// URL(string:) rejects link text that carries raw non-ASCII
    /// characters, which is exactly how Apple Music links for Chinese
    /// albums arrive when copied out of share text or an address bar
    /// (the album-name slug shows as Chinese characters instead of
    /// percent escapes). Encode whatever cannot appear literally in a
    /// URL and try again; existing percent escapes pass through.
    private static func lenientURL(from raw: String) -> URL? {
        if let url = URL(string: raw) { return url }
        let allowed = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-._~:/?#[]@!$&'()*+,;=%"))
        guard let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: encoded)
    }

    static func extractURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let expression = try? NSRegularExpression(pattern: "https?://[^\\s<>\"，。！？）]+")
        for match in expression?.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) ?? [] {
            guard let range = Range(match.range, in: trimmed) else { continue }
            let raw = String(trimmed[range]).trimmingCharacters(in: CharacterSet(charactersIn: ".,;!?)》"))
            if let url = lenientURL(from: raw), let host = url.host?.lowercased(),
               (["music.163.com", "y.music.163.com", "163cn.tv", "music.apple.com", "itunes.apple.com",
                 "www.kugou.com", "m.kugou.com", "kugou.com"].contains(host)
                || host == "y.qq.com" || host.hasSuffix(".y.qq.com")),
               url.user == nil, url.password == nil {
                if host == "itunes.apple.com",
                   var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                    components.host = "music.apple.com"
                    if let normalized = components.url { return normalized }
                }
                return url
            }
        }
        return nil
    }

    static func identify(_ text: String) -> PlaylistSource? {
        guard let url = extractURL(text),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return nil }
        if host == "music.apple.com", url.path.contains("/playlist/"),
           url.pathComponents.contains(where: { $0.hasPrefix("pl.") && $0.count > 3 }) { return .apple }
        if host == "music.apple.com", isAppleSongURL(url) { return .apple }
        if host == "music.apple.com", isAppleAlbumURL(url) { return .apple }
        if (host == "music.163.com" || host == "y.music.163.com"),
           ["playlist", "album", "song"].contains(where: { url.path.contains($0) || (url.fragment ?? "").contains($0) }) { return .netease }
        if host == "163cn.tv" { return .netease }
        if host == "y.qq.com" || host.hasSuffix(".y.qq.com") {
            let lowerPath = url.path.lowercased()
            if lowerPath.contains("playlist") || lowerPath.contains("playsquare")
                || lowerPath.contains("taoge") || lowerPath.contains("fcgi-bin/u")
                || lowerPath.contains("albumdetail") || lowerPath.contains("songdetail")
                || lowerPath.contains("/album") || lowerPath.contains("/song") {
                return .qq
            }
            if let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
               items.contains(where: { ["disstid", "tid", "id", "albummid", "songmid", "songid"].contains($0.name.lowercased()) && !($0.value ?? "").isEmpty }) {
                return .qq
            }
        }
        if host.hasSuffix("kugou.com"), url.path.contains("/special/") { return .kugou }
        return nil
    }

    /// An Apple Music song link: either the /song/ form, or an album
    /// link whose ?i= query names the track.
    static func isAppleSongURL(_ url: URL) -> Bool {
        guard url.host?.lowercased() == "music.apple.com" else { return false }
        if url.path.contains("/song/") { return true }
        guard url.path.contains("/album/") else { return false }
        return (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .contains { $0.name == "i" && !($0.value ?? "").isEmpty }
    }

    /// An Apple Music album link without ?i=: the whole album. amdl
    /// downloads every track from the album URL itself, the same way it
    /// handles a playlist URL, so albums ride the direct-link path
    /// alongside songs and playlists.
    static func isAppleAlbumURL(_ url: URL) -> Bool {
        guard url.host?.lowercased() == "music.apple.com" else { return false }
        guard url.path.contains("/album/") else { return false }
        return !isAppleSongURL(url)
    }
}

/// One skipped song with the closest catalog candidate the matcher
/// rejected, presented in the review list for a manual decision.
struct ReviewableSkip: Identifiable, Equatable {
    let id: String
    let jobID: String
    let entryIndex: Int
    let title: String
    let artist: String
    let candidateTitle: String
    let candidateArtist: String
    let candidateAlbum: String?
    let reason: String
    let score: Double
}

/// Which download channel a run tries first. Apple-first keeps the
/// long-standing behaviour (catalog matching; NetEase only fills gaps).
/// NetEase-first downloads straight from NetEase by track ID under the
/// signed-in account's entitlements, and Apple matching fills the gaps.
enum DownloadStrategy: String {
    case appleFirst, neteaseFirst
}

/// Pure guards for download loop detection, retry caps, and storefront precheck.
enum DownloadLoopGuard {
    static let maxAttempts = 3

    static func backoffSeconds(attemptsUsed: Int) -> Int? {
        switch attemptsUsed {
        case 1: return 5
        case 2: return 15
        default: return nil
        }
    }

    static func storefront(from urlString: String) -> String? {
        guard let url = URL(string: urlString),
              url.host == "music.apple.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let first = parts.first, first.count == 2,
              first.allSatisfy({ $0.isLetter }) else { return nil }
        return first.lowercased()
    }

    static func configStorefront(from config: String) -> String? {
        guard let range = config.range(
            of: "(?m)^storefront:[ \\t]*\"?([A-Za-z]{2})\"?[ \\t]*$",
            options: .regularExpression) else { return nil }
        let line = config[range]
        let code = line.split(separator: ":").last?
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"")))
        return code?.lowercased()
    }

    static func configProxy(from config: String) -> String? {
        guard let range = config.range(
            of: "(?m)^proxy:[ \\t]*\"?([^\"\\n#]*)\"?[ \\t]*$",
            options: .regularExpression) else { return nil }
        let line = String(config[range])
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let value = line[line.index(after: colon)...]
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'")))
        return value.isEmpty ? nil : value
    }

    /// Rewrites host-loopback proxy URLs (`127.0.0.1` / `localhost`) to QEMU SLIRP's
    /// host gateway (`10.0.2.2`) so wrapper-lite inside the guest VM can reach a local proxy.
    static func guestProxyURL(from proxy: String) -> String {
        let trimmed = proxy.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, var comps = URLComponents(string: trimmed), let host = comps.host else {
            return trimmed
        }
        let lowerHost = host.lowercased()
        if lowerHost == "127.0.0.1" || lowerHost == "localhost" {
            comps.host = "10.0.2.2"
            return comps.string ?? trimmed
        }
        return trimmed
    }

    /// Strips any embedded credentials from a proxy URL before logging.
    static func sanitizedProxySummary(_ proxy: String) -> String {
        guard let comps = URLComponents(string: proxy.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = comps.host, !host.isEmpty else {
            return "已配置"
        }
        let scheme = comps.scheme ?? "http"
        if let port = comps.port { return "\(scheme)://\(host):\(port)" }
        return "\(scheme)://\(host)"
    }

    /// Extracts a real track title from the line immediately following `Track N of M: songs`,
    /// rejecting progress bars, audio-spec lines, errors, JSON, and status notices.
    static func extractTrackTitleCandidate(from rawLine: String) -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 160 else { return nil }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") || trimmed.hasPrefix("===") || trimmed.hasPrefix("---") {
            return nil
        }
        let lower = trimmed.lowercased()
        if lower.contains("downloading") || lower.contains("decrypting")
            || lower.contains("audio integrity") || lower.contains("already exists")
            || lower.contains("lite-server") || lower.contains("wrapper-lite")
            || lower.hasPrefix("warning:") || lower.hasPrefix("queue ") || lower.hasPrefix("track ")
            || lower.hasPrefix("lossless") || lower.hasPrefix("hi-res") || lower.hasPrefix("dolby") {
            return nil
        }
        if trimmed.range(of: "(?<![0-9])\\d{1,3}%", options: .regularExpression) != nil { return nil }
        if trimmed.range(of: "(?i)^\\d{1,2}-bit\\s*/\\s*\\d+\\s*hz", options: .regularExpression) != nil { return nil }
        if extractSanitizedError(from: trimmed) != nil { return nil }
        let stripped = trimmed.replacingOccurrences(of: "^\\d{1,3}\\.\\s+", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty,
              stripped.caseInsensitiveCompare("songs") != .orderedSame,
              stripped.caseInsensitiveCompare("music-videos") != .orderedSame else {
            return nil
        }
        return stripped
    }

    struct ProgressLoopDetector {
        enum Phase: Equatable {
            case idle, downloading, decrypting
        }

        private(set) var peak = 0.0
        private(set) var resets = 0
        private(set) var sawDecrypting = false
        private(set) var phase: Phase = .idle
        private(set) var lastObservedAdvanced = false

        mutating func observe(percent: Double,
                              decrypting: Bool,
                              downloading: Bool = false,
                              threshold: Int = 2) -> Bool {
            lastObservedAdvanced = false
            let incomingPhase: Phase = decrypting ? .decrypting : (downloading ? .downloading : phase)
            if decrypting { sawDecrypting = true }

            // Normal transition from downloading to decrypting: reset peak so
            // Decrypting 0% after Downloading 88% is never treated as a regression.
            if phase == .downloading && incomingPhase == .decrypting {
                phase = .decrypting
                peak = 0
            } else if phase == .decrypting && incomingPhase == .downloading {
                // Falling back from decryption back into downloading without finishing
                // (>= 95%) is a strong signal that decryption/muxing failed and retried.
                resets += 1
                phase = .downloading
                peak = percent
                return resets >= threshold
            } else if incomingPhase != .idle {
                phase = incomingPhase
            }

            // Reaching >= 95% means the current download/decryption phase completed normally;
            // reset peak/resets so the next phase or next track starting at 0% is never misclassified as a loop.
            if percent >= 95 {
                peak = 0
                resets = 0
                sawDecrypting = false
                phase = .idle
                lastObservedAdvanced = true
                return false
            }
            if percent > peak {
                peak = percent
                lastObservedAdvanced = true
                return false
            }
            if percent == peak {
                return false
            }
            // Detect repeated regressions in EITHER downloading or decrypting phases
            // (previously gated on sawDecrypting, which left downloading-phase retry loops undetected).
            let active = sawDecrypting || phase == .downloading || phase == .decrypting
            if active, peak >= 8, peak < 95, percent <= peak - 5 {
                resets += 1
                peak = percent
                return resets >= threshold
            }
            return false
        }
    }

    private static func extractEndpointTag(from lower: String) -> String? {
        for endpoint in ["/key", "/m3u8", "/license", "/webplayback", "/lyrics", "/status"] {
            if lower.contains(endpoint) { return endpoint }
        }
        return nil
    }

    private static func extractStatusCode(from trimmed: String, codes: String) -> String? {
        let pattern = "(?i)(?:http(?:/[0-9.]+)?|status|code|error|err|fail(?:ed)?|resty|response|returned)[^0-9\\n]{0,18}\\b(\(codes))\\b"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: trimmed) else {
            return nil
        }
        return String(trimmed[range])
    }

    /// Extracts a concise, user-safe failure reason from an amdl/wrapper output line
    /// without ever leaking cookies, authorization headers, or media-user-tokens.
    /// Preserves the failing sub-endpoint (e.g. `/key`, `/m3u8`) and real HTTP status code when present.
    static func extractSanitizedError(from rawLine: String) -> (reason: String, isPermanentSkip: Bool)? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Never misclassify track header lines (e.g. "Track 1 of 500: 500 Miles" or
        // "Track 2 of 404: Room 404") as HTTP errors.
        if trimmed.range(of: "Track \\d+ of \\d+", options: .regularExpression) != nil {
            return nil
        }
        let lower = trimmed.lowercased()
        let endpoint = extractEndpointTag(from: lower)
        let endpointSuffix = endpoint.map { " @ \($0)" } ?? ""
        // Never treat lines carrying credentials/tokens as loggable diagnostics.
        let secretMarkers = ["media-user-token", "authorization:", "bearer ", "cookie:", "set-cookie"]
        if secretMarkers.contains(where: { lower.contains($0) }) {
            return ("认证或请求头异常\(endpointSuffix)，请重新登录 Apple 账号后重试", false)
        }
        if lower.contains("not available") || lower.contains("unavailable") || lower.contains("no salable") {
            return ("当前地区/账号不可用（无版权或未上架），已跳过", true)
        }
        if lower.contains("skipping") && !lower.contains("skipping conversion") {
            return ("下载器已跳过该曲目", true)
        }
        if lower.contains("temari library error") {
            return ("缺少可用的解密动态库（libtemari）", false)
        }
        if lower.contains("detected alac error") || lower.contains("bad alac")
            || lower.contains("decrypt") && (lower.contains("fail") || lower.contains("error"))
            || lower.contains("write moov") || lower.contains("no mdat box") {
            return ("音频解密或封装失败（ALAC/MP4 封装异常\(endpointSuffix)）", false)
        }
        if let code = extractStatusCode(from: trimmed, codes: "401|403") {
            return ("Apple 播放授权被拒绝（HTTP \(code)\(endpointSuffix)，请确认账号地区与登录状态）", false)
        }
        if (lower.contains("forbidden") || lower.contains("unauthorized"))
            && (lower.contains("http") || lower.contains("status") || lower.contains("error") || lower.contains("resty") || lower.contains("fail")) {
            return ("Apple 播放授权被拒绝（HTTP 401/403\(endpointSuffix)，请确认账号地区与登录状态）", false)
        }
        if let code = extractStatusCode(from: trimmed, codes: "404") {
            return ("目标地区曲库未找到该音频流（HTTP \(code)\(endpointSuffix)）", false)
        }
        if lower.contains("not found") && (lower.contains("http") || lower.contains("status") || lower.contains("error") || lower.contains("resty") || lower.contains("fail")) {
            return ("目标地区曲库未找到该音频流（HTTP 404\(endpointSuffix)）", false)
        }
        if let code = extractStatusCode(from: trimmed, codes: "429") {
            return ("请求过于频繁被限流（HTTP \(code)\(endpointSuffix)），请稍后重试", false)
        }
        if lower.contains("rate limit") || lower.contains("too many requests") {
            return ("请求过于频繁被限流（HTTP 429\(endpointSuffix)），请稍后重试", false)
        }
        if let code = extractStatusCode(from: trimmed, codes: "500|502|503|504") {
            return ("Apple 下载服务或上游接口暂时不可用（HTTP \(code)\(endpointSuffix)）", false)
        }
        if lower.contains("service unavailable") {
            return ("Apple 下载服务或上游接口暂时不可用（HTTP 503\(endpointSuffix)）", false)
        }
        if lower.contains("connection refused") || lower.contains("dial tcp") {
            return ("本地下载服务或网络连接被拒绝\(endpointSuffix)，请检查登录服务与网络代理", false)
        }
        if lower.contains("timeout") || lower.contains("timed out") || lower.contains("deadline exceeded") {
            return ("下载请求超时\(endpointSuffix)，请检查网络连接或代理设置", false)
        }
        if lower.contains("unexpected eof") || lower.contains("read_frame_eof") || lower.contains("stream_closed") {
            return ("音频流下载中断（网络提前断开 EOF\(endpointSuffix)）", false)
        }
        if lower.contains("warn resty") || lower.contains("failed to get m3u8") || lower.contains("m3u8") && lower.contains("fail") {
            let tag = endpoint ?? "/m3u8"
            return ("获取音频流清单（\(tag)）失败，接口反复重试未成功", false)
        }
        if lower.contains("failed to rip song") || lower.contains("error downloading") || lower.contains("failed to get") {
            return ("曲目下载或拉流失败（接口返回错误\(endpointSuffix)）", false)
        }
        return nil
    }

    static func isWrapperSession500Error(_ reason: String) -> Bool {
        let lower = reason.lowercased()
        let isServerErr = lower.contains("http 500") || lower.contains("http 502") || lower.contains("http 503")
        let isAuthEndpoint = lower.contains("@ /key") || lower.contains("@ /lyrics") || lower.contains("@ /license")
        return isServerErr && isAuthEndpoint
    }

    static func isTemporaryDownloadArtifact(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        if name.contains(".tmp-") || name.hasSuffix(".tmp") || name.hasSuffix(".part") {
            return true
        }
        return false
    }
}

enum FolderImportPresentation: String, CaseIterable, Identifiable {
    case keepOriginal = "保持原专辑"
    case playlistOnly = "仅建播放列表"
    case coverFlowAlbum = "Cover Flow 专辑"

    var id: String { rawValue }
}

struct FolderFormatPreflight: Equatable, Sendable {
    let directCount: Int
    let sameSpecConvertCount: Int
    let highResDeferredCount: Int
    let unsupportedCount: Int
    let unsupportedSamples: [String]
    let targetSummary: String
}

@MainActor
final class BridgeModel: ObservableObject {
    @Published var source = ""
    @Published private(set) var selectedPlaylist: PlaylistSelection?
    private var pendingPlaylist: PlaylistSelection?
    private var downloadIssue: String?
    @Published var busy = false
    @Published var importing = false
    @Published var phase = "待开始"
    @Published var taskTitle = "没有活动任务"
    @Published var taskDetail = "下载完成后不会自动导入设备"
    @Published var percent = 0.0
    @Published var queue: Int?
    @Published var completed = 0
    @Published var skipped = 0
    @Published var failed = false
    @Published var settingsExpanded = false
    @Published var logsExpanded = false
    @Published var reviewsExpanded = false
    @Published private(set) var reviewableSkips: [ReviewableSkip] = []
    @Published var logs = ["Music Bridge 已就绪"]
    @Published var device: IPodDevice?
    @Published private(set) var availableDevices: [IPodDevice] = []
    @Published private(set) var selectedDeviceKey = ""
    @Published private(set) var checkingDevice = false
    @Published private(set) var loadingLocalState = false
    @Published var importMode: IPodImportMode = .automatic
    @Published private(set) var selectedFolderURL: URL?
    @Published private(set) var selectedFolderTrackCount = 0
    @Published private(set) var selectedFolderBytes: Int64 = 0
    @Published private(set) var selectedFolderPreflight: FolderFormatPreflight?
    @Published private(set) var selectedFolderPreflighting = false
    @Published var folderPresentation: FolderImportPresentation = .coverFlowAlbum
    @Published var coverFlowAlbumName = ""
    @Published private(set) var coverFlowCustomCoverURL: URL?
    @Published private(set) var coverFlowPreviewImage: NSImage?
    @Published var nativePresentation: NativeImportPresentation?
    @Published var rockboxPreview: RockboxImportPreview?
    @Published var compatibilityDetails = false
    @Published var nativeSelectedIDs = Set<String>()
    @Published var selectedProfileID = IPodKnowledge.defaultImportProfileID
    @Published var nativeInitializationAcknowledged = false
    @Published var nativePlaybackIssue = ""
    @Published var nativeTask: NativeImportTask? {
        didSet {
            if let task = nativeTask {
                nativeTaskWriter.enqueue(task, root: root) { [weak self] message in
                    Task { @MainActor in self?.log("任务记录未保存：" + message) }
                }
            }
        }
    }
    private var userConfirmedModels: [String: String] = [:]
    var nativePlan: NativeImportPlan? {
        get { if case .plan(let p) = nativePresentation { return p }; return nil }
        set { nativePresentation = newValue.map { .plan($0) } }
    }
    var nativeReview: NativeConversionReview? {
        get { if case .conversion(let r) = nativePresentation { return r }; return nil }
        set { nativeSelectedIDs = []; nativePresentation = newValue.map { .conversion($0) } }
    }
    @Published private(set) var deviceIOFailure = false
    @Published var wrapperReady = false
    @Published private(set) var wrapperStarting = false
    @Published private(set) var accountStorefront: String?
    @Published var checkingService = false
    @Published var connectionDetail = "尚未检查本地服务"
    @Published private(set) var neteaseNickname: String?
    @Published private(set) var neteaseIsVIP = false
    @Published private(set) var neteaseQRImage: NSImage?
    @Published private(set) var neteaseLoginPhaseText = ""
    private var neteaseCookieHeader: String?
    private var neteaseLoginTask: Task<Void, Never>?
    @Published var originalCover: Bool {
        didSet { preferences.set(originalCover, forKey: "originalCover") }
    }
    @Published var ipodCover256: Bool {
        didSet { preferences.set(ipodCover256, forKey: "ipodCover256") }
    }
    /// True once the Apple download service has ever reported ready on
    /// this machine; the first-run login guidance keys off it.
    @Published private(set) var appleServiceSeenReady = false
    /// Last outcome of an Apple login attempt, shown right where the
    /// login buttons live (settings card and download banner) so a
    /// click can never fail silently onto another page.
    @Published private(set) var appleLoginNote: String?
    /// True when the downloader or the wrapper is not in place yet;
    /// the login surfaces then offer one-tap provisioning instead of
    /// sending the user off to fetch files by hand.
    /// Expected component pack release tag; checked on startup and in Settings
    /// so stale pre-components-6 installs surface a clear one-click reinstall prompt.
    nonisolated static let expectedComponentPackVersion = "components-6"

    nonisolated static func currentArchitecturePodkitName() -> String {
        #if arch(arm64)
        return "podkit-arm64"
        #elseif arch(x86_64)
        return "podkit-x64"
        #else
        return "podkit"
        #endif
    }

    nonisolated static func resolvePackedPodkit(
        in extracted: URL,
        archName: String = currentArchitecturePodkitName()
    ) -> URL? {
        let fm = FileManager.default
        let isRegularFile: (URL) -> Bool = { url in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        let candidates = [
            extracted.appendingPathComponent(archName),
            extracted.appendingPathComponent("work/native-tools/podkit-0.6.0/\(archName)"),
            extracted.appendingPathComponent("native-tools/podkit-0.6.0/\(archName)"),
            extracted.appendingPathComponent("podkit-0.6.0/\(archName)"),
            extracted.appendingPathComponent("work/native-tools/podkit-0.6.0/podkit"),
            extracted.appendingPathComponent("native-tools/podkit-0.6.0/podkit"),
            extracted.appendingPathComponent("podkit-0.6.0/podkit"),
            extracted.appendingPathComponent("podkit")
        ]
        if let direct = candidates.first(where: isRegularFile) {
            return direct
        }
        guard let walker = fm.enumerator(at: extracted, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return nil
        }
        var fallback: URL?
        while let item = walker.nextObject() as? URL {
            guard isRegularFile(item) else { continue }
            if item.lastPathComponent == archName { return item }
            if item.lastPathComponent == "podkit", fallback == nil { fallback = item }
        }
        return fallback
    }

    /// Installs the architecture-matched podkit binary from an extracted component pack
    /// into `<componentsRoot>/work/native-tools/podkit-0.6.0/podkit` with 0755 permissions.
    /// Throws explicitly when missing so a broken pack can never skip podkit silently.
    @discardableResult
    nonisolated static func installPodkit(
        from extracted: URL,
        into componentsRoot: URL,
        archName: String = currentArchitecturePodkitName()
    ) throws -> URL {
        let fm = FileManager.default
        guard let packedPodkit = resolvePackedPodkit(in: extracted, archName: archName) else {
            throw NSError(
                domain: "MusicBridge",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "组件包缺少当前架构的原生写入引擎（\(archName)），已中止安装"]
            )
        }
        let targetPodkitDir = componentsRoot.appendingPathComponent("work/native-tools/podkit-0.6.0", isDirectory: true)
        try fm.createDirectory(at: targetPodkitDir, withIntermediateDirectories: true)
        let targetPodkit = targetPodkitDir.appendingPathComponent("podkit")
        if fm.fileExists(atPath: targetPodkit.path) { try fm.removeItem(at: targetPodkit) }
        try fm.copyItem(at: packedPodkit, to: targetPodkit)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetPodkit.path)
        let siblingNode = packedPodkit.deletingLastPathComponent().appendingPathComponent("musicbridge-libgpod.node")
        if fm.fileExists(atPath: siblingNode.path) {
            let targetNode = targetPodkitDir.appendingPathComponent("musicbridge-libgpod.node")
            if fm.fileExists(atPath: targetNode.path) { try fm.removeItem(at: targetNode) }
            try? fm.copyItem(at: siblingNode, to: targetNode)
        }
        return targetPodkit
    }

    nonisolated static func componentVersionFile(in componentsRoot: URL) -> URL {
        componentsRoot.appendingPathComponent(".component-pack-version")
    }

    nonisolated static func checkComponentVersion(in componentsRoot: URL) -> (installed: String?, outdated: Bool) {
        let marker = componentVersionFile(in: componentsRoot)
        let installed = (try? String(contentsOf: marker, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = (installed?.isEmpty == false) ? installed : nil
        return (resolved, resolved != expectedComponentPackVersion)
    }

    nonisolated static func checkComponentIntegrity(
        componentsRoot: URL,
        podkitInstalled: Bool
    ) -> (installed: String?, podkitMissing: Bool, outdated: Bool) {
        let version = checkComponentVersion(in: componentsRoot)
        let missingPodkit = !podkitInstalled
        return (version.installed, missingPodkit, version.outdated || missingPodkit)
    }

    /// Standalone lightweight static ffmpeg pack (`ffmpeg-1` GitHub release asset),
    /// verified by SHA-256 and installed into `<componentsRoot>/bin/ffmpeg` (0755)
    /// so macOS users without Homebrew can run native iPod import & conversions out of the box.
    nonisolated static func ffmpegPackSpec(forArch arch: String? = nil) -> (url: URL, sha256: String, archLabel: String) {
        let resolved: String = {
            if let arch { return arch }
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x64"
            #else
            return "arm64"
            #endif
        }()
        if resolved == "x64" || resolved == "x86_64" {
            return (
                URL(string: "https://github.com/ZexinLiu725/music-bridge/releases/download/ffmpeg-1/ffmpeg-x64.zip")!,
                "bbf3a00c5b3afcd0ff2f13691813c5a581c6d9efeebb1a53c1d604346922a4a9",
                "x64"
            )
        }
        return (
            URL(string: "https://github.com/ZexinLiu725/music-bridge/releases/download/ffmpeg-1/ffmpeg-arm64.zip")!,
            "095f0b30227b0d028f8ee5c14eb099ec19f68b6375d4c367042135adb267c084",
            "arm64"
        )
    }

    @discardableResult
    nonisolated static func installFFmpeg(from extracted: URL, into componentsRoot: URL) throws -> URL {
        let fm = FileManager.default
        let isRegularFile: (URL) -> Bool = { url in
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
        let candidates = [
            extracted.appendingPathComponent("ffmpeg"),
            extracted.appendingPathComponent("bin/ffmpeg"),
            extracted.appendingPathComponent("ffmpeg-arm64"),
            extracted.appendingPathComponent("ffmpeg-x64")
        ]
        var found = candidates.first(where: isRegularFile)
        if found == nil, let walker = fm.enumerator(at: extracted, includingPropertiesForKeys: [.isRegularFileKey]) {
            while let item = walker.nextObject() as? URL {
                guard isRegularFile(item) else { continue }
                let name = item.lastPathComponent
                if name == "ffmpeg" || name == "ffmpeg-arm64" || name == "ffmpeg-x64" {
                    found = item
                    break
                }
            }
        }
        guard let packedFFmpeg = found else {
            throw NSError(
                domain: "MusicBridge",
                code: 8,
                userInfo: [NSLocalizedDescriptionKey: "ffmpeg 安装包内容不完整（未找到 ffmpeg 可执行文件）"]
            )
        }
        let binDir = componentsRoot.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: binDir, withIntermediateDirectories: true)
        let target = binDir.appendingPathComponent("ffmpeg")
        if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
        try fm.copyItem(at: packedFFmpeg, to: target)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        let licenseSrc = packedFFmpeg.deletingLastPathComponent().appendingPathComponent("LICENSE")
        if isRegularFile(licenseSrc) {
            let licenseDst = binDir.appendingPathComponent("ffmpeg.LICENSE")
            if fm.fileExists(atPath: licenseDst.path) { try? fm.removeItem(at: licenseDst) }
            try? fm.copyItem(at: licenseSrc, to: licenseDst)
        }
        return target
    }

    @Published private(set) var componentsMissing = false
    @Published private(set) var installedComponentVersion: String?
    @Published private(set) var componentsOutdated = false
    @Published private(set) var podkitMissing = false
    @Published private(set) var ffmpegMissing = false
    @Published private(set) var installingFFmpeg = false
    @Published private(set) var ffmpegInstallNote: String?
    /// True while the components pack is being downloaded or laid down.
    @Published private(set) var provisioning = false
    @Published private(set) var provisionProgress: Double = 0
    @Published private(set) var hasComponentResumeData = false
    private var provisionTask: Task<Void, Never>?
    private var activeProvisionDownload: URLSessionDownloadTask?
    private var provisionProgressObservation: NSKeyValueObservation?
    @Published var fallbackEnabled: Bool {
        didSet { preferences.set(fallbackEnabled, forKey: "fallbackSourceEnabled") }
    }
    @Published var downloadStrategy: DownloadStrategy {
        didSet { preferences.set(downloadStrategy.rawValue, forKey: "downloadStrategy") }
    }
    @Published var quality: AudioQuality {
        didSet { preferences.set(quality.rawValue, forKey: "audioQuality") }
    }

    let root: URL
    /// Fixed home for the downloadable components (downloader + wrapper):
    /// ~/Library/Application Support/MusicBridge. They used to live inside
    /// the project folder (root), which made setup depend on where the
    /// user happened to put the app — launched from a disk image or from
    /// /Applications that folder is not writable, and provisioning failed
    /// with a raw system error a beginner cannot act on. Application
    /// Support is always the user's own writable directory.
    let componentsRoot: URL
    var wrapperDir: URL { componentsRoot.appendingPathComponent("work/wrapper-lite-macos", isDirectory: true) }
    var nativeHelperBundled: Bool { NativeLibraryService.resolveHelperURL(root: root) != nil }
    var podkitAvailable: Bool { NativeIPodImporter(root: root).engineURL() != nil }
    var ffmpegAvailable: Bool {
        (try? NativeAudioTools.tool("ffmpeg")) != nil
    }
    private let runner: DownloaderRunner
    private let importer = IPodImporter()
    private var workflow: Task<Void, Never>?
    private var observations: [NSObjectProtocol] = []
    private var generation = UUID()
    private var snapshot: [URL: FileSignature] = [:]
    private var progressMonitor: Task<Void, Never>?
    @Published private(set) var currentJob: DownloadJob?
    private var downloadJob: DownloadJob? {
        didSet { currentJob = downloadJob }
    }
    /// Why NetEase could not serve a track in NetEase-first mode, keyed by
    /// track ID, so wrap-up can annotate the ledger instead of retrying a
    /// download that cannot succeed.
    private var neteasePrefetchNotes: [String: String] = [:]
    private var jobCurrentIndex: Int?
    private var appleBatchTrackIndex: Int?
    private var appleBatchCurrentOrdinal: Int?
    private var appleBatchOrdinalToIndex: [Int: Int] = [:]
    private var appleBatchSameTrackRepeats = 0
    private var appleBatchTrackError: String?
    private var appleBatchTrackSkipped = false
    private var awaitingAppleBatchTrackTitle = false
    private var currentSongPermanentSkipReason: String?
    private var currentSongErrorDetail: String?
    private var lastLoggedErrorKey: String?
    private var currentSongAlreadyExists = false
    private var consecutiveHardFailures = 0
    private var consecutiveWrapperSession500Count = 0
    private var jobBaseline: [URL: FileSignature] = [:]
    private var songWatchdog: Task<Void, Never>?
    private var appleLoginPoll: Task<Void, Never>?
    private var wrapperWarmupTask: Task<Void, Never>?
    private var appleServiceProcess: Process?
    private var songTimedOut = false
    private var songLoopFailure = false
    private var songLoopPhase: DownloadLoopGuard.ProgressLoopDetector.Phase = .idle
    private var loopDetector = DownloadLoopGuard.ProgressLoopDetector()
    private var lastDownloadActivity = Date()
    private let preferences: UserDefaults
    private let deviceProvider: () -> [IPodDevice]
    private let usesSystemDeviceProvider: Bool
    private let nativeTaskWriter = NativeTaskWriter()
    private var deviceScan: Task<Void, Never>?
    private var deviceScanToken = UUID()
    private var localStateRestore: Task<Void, Never>?
    private var localStateRestoreToken = UUID()
    private var projectAccessURL: URL?
    private var deviceTimer: Timer?
    private var shutDown = false

    init(root: URL, preferences: UserDefaults = .standard,
         deviceProvider: (() -> [IPodDevice])? = nil,
         monitorDevices: Bool = true,
         componentsRoot: URL? = nil,
         runner: DownloaderRunner = DownloaderRunner()) {
        self.root = root
        self.componentsRoot = componentsRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("MusicBridge", isDirectory: true)
        self.runner = runner
        self.preferences = preferences
        self.deviceProvider = deviceProvider ?? { IPodImporter().mountedDevices() }
        usesSystemDeviceProvider = deviceProvider == nil
        originalCover = preferences.object(forKey: "originalCover") as? Bool ?? true
        ipodCover256 = preferences.object(forKey: "ipodCover256") as? Bool ?? true
        appleServiceSeenReady = preferences.bool(forKey: "appleServiceWasReady")
        accountStorefront = preferences.string(forKey: "appleAccountStorefront")
        fallbackEnabled = preferences.object(forKey: "fallbackSourceEnabled") as? Bool ?? true
        downloadStrategy = DownloadStrategy(rawValue: preferences.string(forKey: "downloadStrategy") ?? "") ?? .appleFirst
        // Default to the 48 kHz lossless tier: higher sample rates stutter on
        // the iPod Classic, so Hi-Res is an explicit choice, never the default.
        quality = AudioQuality(rawValue: preferences.string(forKey: "audioQuality") ?? "") ?? .lossless
        neteaseCookieHeader = preferences.string(forKey: "neteaseCookieHeader")
        neteaseNickname = preferences.string(forKey: "neteaseNickname")
        neteaseIsVIP = (preferences.object(forKey: "neteaseVipType") as? Int ?? 0) > 0
        loadPersistedLogs()
        if !usesSystemDeviceProvider {
            selectedPlaylist = PlaylistLibrary(root: root).load()
            nativeTask = NativeImportTask.load(root: root)
            nativePlaybackIssue = nativeTask?.playbackIssue ?? ""
            if let selectedPlaylist { source = selectedPlaylist.sourceURL.absoluteString }
        }
        runner.onOutput = { [weak self] line in self?.receive(line) }
        runner.onStarted = { [weak self] in
            self?.phase = "正在下载"
            self?.taskTitle = "正在下载音乐"
            self?.monitorDownloadedFiles()
        }
        runner.onFinished = { [weak self] status in self?.finished(status) }
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observations.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.requestDeviceRefresh() }
            })
        }
        requestDeviceRefresh()
        if usesSystemDeviceProvider {
            restoreLocalRecords()
        }
        if monitorDevices {
            deviceTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.requestDeviceRefresh() }
            }
        }
        if neteaseCookieHeader != nil {
            Task { @MainActor in await self.refreshNeteaseAccount() }
        }
        Task { @MainActor in await self.checkService() }
        if usesSystemDeviceProvider {
            Task { @MainActor in await self.checkForAppUpdate() }
        }
    }

    /// The newest app release on GitHub, when it is newer than the
    /// running build and the user has not dismissed this exact version.
    /// Drives the update banner; nil means nothing to show.
    @Published var availableUpdate: AppRelease?

    /// Once-a-day, fully silent update check: any failure (offline,
    /// GitHub unreachable, unexpected payload) simply shows nothing.
    /// Users kept hitting long-fixed bugs on old builds because
    /// nothing ever told them a newer version existed.
    func checkForAppUpdate() async {
        guard let current = UpdateChecker.currentVersion() else { return }
        let now = Date().timeIntervalSince1970
        if now - preferences.double(forKey: "lastUpdateCheckAt") < 24 * 60 * 60 { return }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/ZexinLiu725/music-bridge/releases?per_page=10")!)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        preferences.set(now, forKey: "lastUpdateCheckAt")
        guard let release = UpdateChecker.pickAppRelease(from: data),
              UpdateChecker.isNewer((release.major, release.minor), than: current),
              preferences.string(forKey: "dismissedUpdateTag") != release.tag else { return }
        availableUpdate = release
    }

    func dismissUpdate() {
        if let update = availableUpdate {
            preferences.set(update.tag, forKey: "dismissedUpdateTag")
        }
        availableUpdate = nil
    }

    var canImport: Bool { device?.canImport == true && !deviceIOFailure && !loadingLocalState && !busy && !importing && !shutDown }
    var resolvedImportMode: IPodImportMode? { device?.resolvedMode(importMode) }
    var needsNativeInitialization: Bool {
        guard let device, !device.hasNativeDatabase, !device.hasCompressedNativeDatabase, !device.nativeDatabaseUnreadable else { return false }
        return importMode == .native || (importMode == .automatic && !device.isRockbox)
    }
    var importActionTitle: String {
        if importing { return "正在导入" }
        if needsNativeInitialization { return "建立原生音乐库" }
        switch resolvedImportMode {
        case .rockbox: return "Rockbox 导入"
        case .native: return "预览原生导入"
        default: return "开始导入"
        }
    }
    var importHint: String {
        if loadingLocalState { return "正在读取本地歌单记录；系统文件访问等待不会阻塞窗口。" }
        if device == nil { return availableDevices.isEmpty ? "连接设备后读取实际曲库与设备信息；普通存储盘不会作为 iPod。" : "请选择要导入的设备，不会自动切换到其他设备。" }
        let requestingNative = importMode == .native || (importMode == .automatic && device?.isRockbox == false)
        if requestingNative && device?.identity.nativeFamilyUnsupported == true { return "该机型暂未适配原生曲库写入；已识别的 Rockbox 导入路径仍可使用。" }
        if requestingNative && device?.nativeDatabaseUnreadable == true { return "原生数据库未通过读取检查；保留设备数据，请重新连接或恢复曲库。" }
        if requestingNative && device?.hasCompressedNativeDatabase == true && device?.hasNativeDatabase == false { return "检测到压缩原生曲库，当前写入未适配；不会重新初始化。" }
        if needsNativeInitialization { return "尚未建立原生曲库。核对机型后，备份并初始化即可开始导入。" }
        guard let mode = resolvedImportMode else { return "设备未检测到所选音乐库，请切换导入方式。" }
        if mode == .native {
            if device?.identity.permitsNativeImport != true { return "具体机型待确认或未适配，请查看兼容详情。" }
            if NativeIPodImporter(root: root).engineURL() == nil { return "需要 podkit 0.6.0；安装方法见 README。" }
            return "先处理同规格歌曲，剩余项最后选择转换；保留最高规格原文件。"
        }
        if device?.hasNativeDatabase == true && importMode == .automatic {
            return "检测到双系统文件，默认 Rockbox；可手动选择原生导入。"
        }
        return selectedPlaylist.map { "按歌单导入：\($0.name) · 保留原专辑信息" }
            ?? "按原专辑导入本地歌曲；下载后由你决定何时导入。"
    }

    var deviceStatus: String {
        guard let device else { return checkingDevice && availableDevices.isEmpty ? "正在识别" : availableDevices.isEmpty ? "等待连接" : "请选择设备" }
        if deviceIOFailure { return "读写异常" }
        if importing { return "正在导入" }
        switch device.writeState {
        case .writable: return "已挂载"
        case .readOnly: return "设备只读"
        case .unknown: return "权限待确认"
        }
    }

    func refreshDevice() {
        guard !shutDown else { return }
        deviceScanToken = UUID(); deviceScan?.cancel(); checkingDevice = false
        applyDevices(deviceProvider())
    }

    func requestDeviceRefresh() {
        guard !shutDown else { return }
        guard usesSystemDeviceProvider else { refreshDevice(); return }
        guard !checkingDevice else { return }
        checkingDevice = true
        let token = UUID(); deviceScanToken = token
        deviceScan = Task {
            let devices = await Task.detached(priority: .utility) { IPodImporter().mountedDevices() }.value
            guard !Task.isCancelled, !shutDown, deviceScanToken == token else { return }
            checkingDevice = false; applyDevices(devices)
        }
    }

    func selectDevice(_ key: String) {
        guard !busy, !importing else { return }
        selectedDeviceKey = key
        applyDevices(availableDevices)
    }

    private func applyDevices(_ devices: [IPodDevice]) {
        if availableDevices != devices { availableDevices = devices }
        if selectedDeviceKey.isEmpty, devices.count == 1 { selectedDeviceKey = devices[0].selectionKey }
        var detected = devices.first(where: { $0.selectionKey == selectedDeviceKey })
        if let uuid = detected?.volumeIdentifier, detected?.identity.profileID == nil, detected?.identity.conflict == false {
            detected?.identity.userConfirmedProfileID = userConfirmedModels[uuid]
        }
        if device != detected {
            if device?.rootURL != detected?.rootURL || device?.volumeIdentifier != detected?.volumeIdentifier {
                importMode = .automatic
                nativePlan = nil
                deviceIOFailure = false
            }
            device = detected
        }
    }

    func recheckDeviceFiles() {
        guard !busy, !importing, let target = device else { requestDeviceRefresh(); return }
        importing = true; taskDetail = "正在重新读取设备目录；不写入测试文件"
        workflow = Task {
            do {
                try await Task.detached(priority: .utility) {
                    try IPodImporter().validateFilesystem(on: target)
                }.value
                importing = false; refreshDevice()
                guard device?.matchesImportTarget(target) == true else { throw NativeImportError.invalidDevice }
                deviceIOFailure = false; taskDetail = "设备目录读取通过；写入将在导入时核对。"
            } catch {
                importing = false; deviceIOFailure = true
                fail("设备目录检查未通过", error.localizedDescription)
            }
        }
    }

    func confirmUserModel() {
        guard !busy, !importing, var current = device, let uuid = current.volumeIdentifier,
              current.identity.allowsManualProfile(selectedProfileID) else { return }
        userConfirmedModels[uuid] = selectedProfileID
        current.identity.userConfirmedProfileID = selectedProfileID
        device = current; nativePresentation = nil
        log("本次会话按用户确认的型号规划；原始识别信息保留，未修改设备。")
    }

    func revealOriginal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }

    func restoreLocalRecords() {
        guard !shutDown, !busy, !importing else { return }
        localStateRestore?.cancel()
        let token = UUID(), directory = root
        localStateRestoreToken = token; loadingLocalState = true
        taskDetail = "正在后台读取本地记录；若等待较久，可选择项目文件夹来确认文件访问。"
        localStateRestore = Task {
            let saved = await Task.detached(priority: .utility) {
                (PlaylistLibrary(root: directory).load(), NativeImportTask.load(root: directory))
            }.value
            guard !Task.isCancelled, !shutDown, localStateRestoreToken == token else { return }
            if source.isEmpty || source == saved.0?.sourceURL.absoluteString {
                selectedPlaylist = saved.0
                if let selection = saved.0 { source = selection.sourceURL.absoluteString }
            }
            nativeTask = saved.1; nativePlaybackIssue = saved.1?.playbackIssue ?? ""
            loadingLocalState = false
            if phase == "待开始" { taskDetail = "本地记录已读取；下载完成后不会自动导入设备。" }
        }
    }

    func chooseProjectAccess() {
        guard !busy, !importing else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 Music Bridge 项目文件夹"
        panel.message = "仅选择当前项目文件夹，用于读取歌单记录与下载音乐。"
        panel.prompt = "读取此项目"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.directoryURL = root
        panel.begin { [weak self] response in
            Task { @MainActor in
                guard let self, response == .OK, let url = panel.url else { return }
                guard url.standardizedFileURL.path == self.root.standardizedFileURL.path else {
                    self.fail("请选择当前项目文件夹", self.root.path); return
                }
                self.projectAccessURL?.stopAccessingSecurityScopedResource()
                self.projectAccessURL = nil
                if url.startAccessingSecurityScopedResource() { self.projectAccessURL = url }
                self.restoreLocalRecords()
            }
        }
    }

    func initializeNativeLibrary(_ request: NativeInitializationRequest) {
        guard nativeInitializationAcknowledged, canImport, device?.matchesImportTarget(request.device) == true else { return }
        let target = request.device, profile = selectedProfileID, directory = root, session = generation
        nativePresentation = nil; importing = true; failed = false; percent = 0
        phase = "初始化原生曲库"; taskTitle = "正在备份设备信息"
        workflow = Task { [self] in
            do {
                let backup = try await Task.detached(priority: .userInitiated) {
                    try NativeLibraryService(root: directory).initialize(target, profileID: profile) { detail in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == session, !self.shutDown else { return }
                            self.taskDetail = detail
                        }
                    }
                }.value
                guard generation == session, !shutDown else { return }
                importing = false; refreshDevice(); importMode = .native
                percent = 100; phase = "原生曲库已建立"; taskTitle = "空曲库已回读确认"
                taskDetail = "下一步预览所选歌单；初始化配置与实际设备记录分别显示。"
                log("原生曲库初始化完成；设备信息备份：" + backup.path)
            } catch {
                guard generation == session, !shutDown else { return }
                importing = false; refreshDevice(); fail("原生曲库初始化未完成", error.localizedDescription)
            }
        }
    }

    var canEjectNative: Bool {
        guard !busy, !importing, nativePresentation == nil, let task = nativeTask, task.writeVerified,
              !task.ejected, let device, let uuid = task.deviceUUID else { return false }
        return device.volumeIdentifier == uuid && device.rootURL == task.deviceRoot
    }

    func ejectNativeDevice() {
        refreshDevice()
        guard canEjectNative, let target = device else { return }
        let directory = root
        importing = true; taskDetail = "正在请求系统安全弹出 iPod"
        workflow = Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try NativeLibraryService(root: directory).validateMount(target)
                    try NSWorkspace.shared.unmountAndEjectDevice(at: target.rootURL)
                }.value
                importing = false
                if nativeTask?.deviceUUID == target.volumeIdentifier {
                    nativeTask?.ejected = true
                    nativeTask?.stage = "已安全弹出，等待实机检查"
                }
                taskDetail = "请在 iPod 原生菜单检查歌单、封面及播放，再记录结果。"
                refreshDevice()
            } catch {
                importing = false; fail("未能安全弹出", error.localizedDescription)
            }
        }
    }

    func recordNativePlayback(success: Bool) {
        guard nativeTask?.ejected == true else { return }
        nativeTask?.playback = success ? "用户已确认实机播放正常" : "实机反馈有问题"
        nativeTask?.stage = success ? "导入与用户实机确认完成" : "设备写入已核对，等待排查实机问题"
    }

    var canConfirmExternalEjection: Bool {
        guard !busy, !importing, let task = nativeTask, task.writeVerified, !task.ejected else { return false }
        return !FileManager.default.fileExists(atPath: task.deviceRoot.path)
    }

    func confirmExternalEjection() {
        guard canConfirmExternalEjection else { return }
        nativeTask?.ejected = true
        nativeTask?.stage = "用户确认已在系统中安全弹出，等待实机检查"
    }

    func saveNativePlaybackIssue() { nativeTask?.playbackIssue = String(nativePlaybackIssue.prefix(2000)) }

    private func updateNativeProgress(_ detail: String) {
        taskDetail = detail; nativeTask?.stage = detail
        if let range = detail.range(of: "[0-9]+ / [0-9]+", options: .regularExpression) {
            let parts = detail[range].split(separator: "/").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            if parts.count == 2, parts[1] > 0 { percent = min(90, 10 + parts[0] / parts[1] * 65) }
        } else if detail.contains("备份") { percent = 78 }
        else if detail.contains("复制") { percent = 82 }
        else if detail.contains("回读") || detail.contains("重新读取") { percent = 90 }
        else if detail.contains("播放列表") { percent = 95 }
    }

    // MARK: NetEase account

    func startNeteaseLogin() {
        guard !shutDown else { return }
        neteaseLoginTask?.cancel()
        neteaseLoginPhaseText = "正在生成二维码…"
        neteaseLoginTask = Task { [weak self] in
            guard let self else { return }
            do {
                let client = NeteaseAccountClient()
                let qr = try await client.createLoginQR()
                guard !Task.isCancelled, !shutDown else { return }
                neteaseQRImage = qr.image
                neteaseLoginPhaseText = "请用网易云音乐 App 扫码登录"
                var confirmedPolls = 0
                var lastPollDebug = ""
                for _ in 0..<110 {
                    try await Task.sleep(nanoseconds: 2_500_000_000)
                    guard !Task.isCancelled, !shutDown else { return }
                    let poll = await client.pollLogin(key: qr.key)
                    if poll.debug != lastPollDebug {
                        lastPollDebug = poll.debug
                        log("网易云登录\(poll.debug)")
                    }
                    switch poll.result {
                    case .waiting:
                        continue
                    case .scanned:
                        neteaseLoginPhaseText = "已扫码，请在手机上确认登录"
                    case .confirmed:
                        confirmedPolls += 1
                        neteaseLoginPhaseText = "已在手机确认，正在完成登录…"
                        if confirmedPolls >= 4 {
                            neteaseQRImage = nil
                            neteaseLoginPhaseText = ""
                            log("手机已确认，但网易云没有把登录会话发回来；请取消后重新扫码。若反复出现，把这条日志告诉小包包。")
                            return
                        }
                    case .expired:
                        neteaseQRImage = nil
                        neteaseLoginPhaseText = ""
                        log("网易云登录二维码已过期，请重新点扫码登录。")
                        return
                    case .blocked(let message):
                        neteaseQRImage = nil
                        neteaseLoginPhaseText = ""
                        log("网易云登录被风控拦截：\(message)。可以先在这台 Mac 的浏览器里登录一次 music.163.com 再回来扫码，或稍后再试。")
                        return
                    case .success(let cookie):
                        neteaseCookieHeader = cookie
                        preferences.set(cookie, forKey: "neteaseCookieHeader")
                        neteaseQRImage = nil
                        neteaseLoginPhaseText = ""
                        await refreshNeteaseAccount()
                        return
                    }
                }
                neteaseQRImage = nil
                neteaseLoginPhaseText = ""
                log("网易云登录超时，请重试。")
            } catch {
                if error is CancellationError { return }
                guard !Task.isCancelled, !shutDown else { return }
                neteaseQRImage = nil
                neteaseLoginPhaseText = ""
                log("网易云登录失败：\(error.localizedDescription)")
            }
        }
    }

    func cancelNeteaseLogin() {
        neteaseLoginTask?.cancel()
        neteaseQRImage = nil
        neteaseLoginPhaseText = ""
    }

    func logoutNetease() {
        cancelNeteaseLogin()
        neteaseCookieHeader = nil
        neteaseNickname = nil
        neteaseIsVIP = false
        preferences.removeObject(forKey: "neteaseCookieHeader")
        preferences.removeObject(forKey: "neteaseNickname")
        preferences.removeObject(forKey: "neteaseVipType")
        log("已退出网易云登录。")
    }

    func refreshNeteaseAccount() async {
        guard let cookie = neteaseCookieHeader, !cookie.isEmpty else { return }
        do {
            let profile = try await NeteaseAccountClient().fetchProfile(cookieHeader: cookie)
            neteaseNickname = profile.nickname
            neteaseIsVIP = profile.isVIP
            preferences.set(profile.nickname, forKey: "neteaseNickname")
            preferences.set(profile.vipType, forKey: "neteaseVipType")
            log("网易云已登录：\(profile.nickname)（\(profile.isVIP ? "黑胶 VIP" : "普通账号")）；网易云通道将按此账号权益取流。")
        } catch {
            log("网易云登录状态校验失败（登录可能已过期）：\(error.localizedDescription)")
        }
    }

    func checkService() async {
        guard !checkingService, !shutDown else { return }
        checkingService = true
        defer { checkingService = false }
        migrateComponentsIfNeeded()
        // Component self-check first: a live wrapper is useless if the
        // downloader binary or its launcher is missing from the folder.
        let files = FileManager.default
        var missing: [String] = []
        if !files.isExecutableFile(atPath: componentsRoot.appendingPathComponent("amdl").path) { missing.append("下载器 amdl") }
        if !files.fileExists(atPath: componentsRoot.appendingPathComponent("libtemari.dylib").path) { missing.append("解密动态库") }
        if !files.fileExists(atPath: wrapperDir.appendingPathComponent("start-local.sh").path) { missing.append("解密服务启动脚本") }
        if files.fileExists(atPath: wrapperDir.appendingPathComponent("login-local.sh").path), !dataDiskValid() { missing.append("登录数据盘") }
        componentsMissing = !missing.isEmpty || !files.fileExists(atPath: wrapperDir.appendingPathComponent("login-local.sh").path)
        hasComponentResumeData = files.fileExists(atPath: componentsResumeFile.path)
        let hasPodkit = podkitAvailable
        ffmpegMissing = !ffmpegAvailable
        if !componentsMissing {
            let integrity = Self.checkComponentIntegrity(componentsRoot: componentsRoot, podkitInstalled: hasPodkit)
            let previouslyOutdated = componentsOutdated
            let previouslyMissingPodkit = podkitMissing
            installedComponentVersion = integrity.installed
            podkitMissing = integrity.podkitMissing
            componentsOutdated = integrity.outdated
            if integrity.podkitMissing && !previouslyMissingPodkit {
                log("组件自检提示：缺少原生写入引擎 podkit，建议在「设置 → 组件与服务」点「一键更新组件」补齐（保留 Apple 登录态与曲库）。")
            } else if integrity.outdated && !previouslyOutdated && !integrity.podkitMissing {
                log("组件版本提示：已安装版本（\(integrity.installed ?? "未知/旧版")）与预期（\(Self.expectedComponentPackVersion)）不一致，建议在「设置 → 组件与服务」点「一键更新组件」。")
            }
        } else {
            installedComponentVersion = nil
            podkitMissing = !hasPodkit
            componentsOutdated = false
        }
        if !missing.isEmpty {
            wrapperReady = false
            wrapperStarting = false
            connectionDetail = "组件缺失：\(missing.joined(separator: "、"))"
            if appleLoginNote == nil,
               !files.fileExists(atPath: wrapperDir.appendingPathComponent("login-local.sh").path) {
                appleLoginNote = "没找到登录组件：先到设置页点「一键备齐组件」，等它装好再回来点登录。"
            }
            return
        }
        do {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:12340/status")!)
            request.timeoutInterval = 2
            let (data, response) = try await URLSession.shared.data(for: request)
            guard !shutDown else { return }
            let status = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let isReady = (response as? HTTPURLResponse)?.statusCode == 200 && (status?["code"] as? Int) == 0
            wrapperReady = isReady
            if isReady {
                wrapperStarting = false
                appleLoginNote = nil
                if !appleServiceSeenReady {
                    appleServiceSeenReady = true
                    preferences.set(true, forKey: "appleServiceWasReady")
                }
                if let dataObj = status?["data"] as? [String: Any],
                   let regions = dataObj["regions"] as? [String],
                   let firstRegion = regions.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                   firstRegion.count == 2, firstRegion.allSatisfy({ $0.isLetter }) {
                    if accountStorefront != firstRegion {
                        accountStorefront = firstRegion
                        preferences.set(firstRegion, forKey: "appleAccountStorefront")
                        syncConfigStorefrontIfNeeded(firstRegion, reason: "账号登录地区")
                    }
                }
            }
            connectionDetail = wrapperReady
                ? ("本地下载服务已就绪" + (accountStorefront.map { " · \($0.uppercased()) 区" } ?? " · 组件齐全"))
                : "服务响应异常；点击开始后将重试"
        } catch {
            guard !shutDown else { return }
            wrapperReady = false
            if usesSystemDeviceProvider && (appleServiceSeenReady || dataDiskValid()) {
                warmupWrapperInBackground()
                connectionDetail = wrapperStarting
                    ? "正在后台启动本地下载服务（约 15–20 秒）…"
                    : "本地组件已就绪；点击开始后自动唤醒服务"
            } else {
                wrapperStarting = false
                connectionDetail = "服务尚未启动；点击开始后自动启动"
                if appleLoginNote == nil,
                   !FileManager.default.fileExists(atPath: wrapperDir.appendingPathComponent("login-local.sh").path) {
                    appleLoginNote = "没找到登录组件：先到设置页点「一键备齐组件」，等它装好再回来点登录。"
                }
            }
        }
    }

    private func warmupWrapperInBackground() {
        guard wrapperWarmupTask == nil, !shutDown, !componentsMissing, dataDiskValid(),
              Self.canStartBackgroundWrapper(in: wrapperDir) else { return }
        wrapperStarting = true
        ensureAppleServiceRunning()
        wrapperWarmupTask = Task { [weak self] in
            defer { self?.wrapperWarmupTask = nil }
            for _ in 0..<16 {
                try? await Task.sleep(for: .seconds(2))
                guard let self, !Task.isCancelled, !self.shutDown else { return }
                var req = URLRequest(url: URL(string: "http://127.0.0.1:12340/status")!)
                req.timeoutInterval = 1.5
                if let (data, resp) = try? await URLSession.shared.data(for: req),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let status = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                    let code = status["code"] as? Int
                    if code == 0 {
                        self.wrapperReady = true
                        self.wrapperStarting = false
                        self.appleLoginNote = nil
                        if !self.appleServiceSeenReady {
                            self.appleServiceSeenReady = true
                            self.preferences.set(true, forKey: "appleServiceWasReady")
                        }
                        if let dataObj = status["data"] as? [String: Any],
                           let regions = dataObj["regions"] as? [String],
                           let firstRegion = regions.first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                           firstRegion.count == 2, firstRegion.allSatisfy({ $0.isLetter }) {
                            self.accountStorefront = firstRegion
                            self.preferences.set(firstRegion, forKey: "appleAccountStorefront")
                            self.syncConfigStorefrontIfNeeded(firstRegion, reason: "账号登录地区")
                        }
                        self.connectionDetail = "本地下载服务已就绪" + (self.accountStorefront.map { " · \($0.uppercased()) 区" } ?? " · 组件齐全")
                        return
                    } else {
                        // Service booted and responded with non-zero code (not logged in yet).
                        self.wrapperStarting = false
                        self.connectionDetail = "等待登录 Apple 账号"
                        return
                    }
                }
            }
            self?.wrapperStarting = false
            if self?.wrapperReady == false {
                self?.connectionDetail = "服务按需启动；点击开始下载时自动重连"
            }
        }
    }

    private func syncConfigStorefrontIfNeeded(_ region: String, reason: String) {
        let configURL = root.appendingPathComponent("config.yaml")
        guard let config = try? String(contentsOf: configURL, encoding: .utf8),
              let current = DownloadLoopGuard.configStorefront(from: config),
              current != region else { return }
        let updated = DownloadConfiguration.settingStorefront(region, in: config)
        try? updated.write(to: configURL, atomically: true, encoding: .utf8)
        try? updated.write(to: componentsRoot.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        log("地区同步：已按\(reason)将下载配置由 \(current) 区更新为 \(region) 区。")
    }

    /// The guest mounts the data disk as ext4 (see the guest init:
    /// `mount -t ext4 /dev/vda /data`), so a usable disk must carry
    /// the ext4 superblock magic (0xEF53 at byte 1080). A plain
    /// empty file fails the mount; the login then "succeeds" into
    /// the guest's RAM only and is gone when the login VM exits.
    private func isExt4Disk(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: 1080)) != nil,
              let bytes = try? handle.read(upToCount: 2), bytes.count == 2 else { return false }
        return bytes[0] == 0x53 && bytes[1] == 0xEF
    }

    private func dataDiskValid() -> Bool {
        isExt4Disk(at: wrapperDir.appendingPathComponent("qemu/data.img"))
    }

    /// The login flow boots its own wrapper VM on the same loopback
    /// port (12340) the download service uses, so a service that is
    /// already running makes every login attempt die with a host
    /// forwarding error. Stop the service before a login; the login
    /// poll starts it again once the login lands.
    private func stopAppleServiceForLogin() {
        appleServiceProcess?.terminate()
        appleServiceProcess = nil
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "wrapper-lite-macos/qemu/bin/qemu-system"]
        try? pkill.run()
        pkill.waitUntilExit()
    }

    enum LoginVerificationError: LocalizedError, Equatable {
        case scriptFailed(String)
        case dataDiskUnchanged
        case serviceNotReady
        case missingRegion

        var errorDescription: String? {
            switch self {
            case .scriptFailed(let detail):
                return detail.isEmpty ? "登录窗口执行未成功" : detail
            case .dataDiskUnchanged:
                return "未检测到登录数据盘有新写入（可能未完成密码或二次验证）"
            case .serviceNotReady:
                return "本地下载服务未就绪（/status 未返回成功）"
            case .missingRegion:
                return "本地下载服务未返回有效账号地区信息"
            }
        }
    }

    nonisolated static func loginSessionActiveFile(in wrapperDir: URL) -> URL {
        wrapperDir.appendingPathComponent(".login-session.active")
    }

    nonisolated static func loginSessionResultFile(in wrapperDir: URL) -> URL {
        wrapperDir.appendingPathComponent(".login-session.result")
    }

    nonisolated static func loginSessionLogFile(in wrapperDir: URL) -> URL {
        wrapperDir.appendingPathComponent(".login-session.log")
    }

    /// Returns true while an interactive Apple login session is active in Terminal.
    /// Automatically expires stale markers older than `maxAge` (default 30 min) so
    /// a force-closed Terminal window never permanently blocks background service startup.
    nonisolated static func isLoginSessionActive(in wrapperDir: URL, maxAge: TimeInterval = 1800) -> Bool {
        let marker = loginSessionActiveFile(in: wrapperDir)
        let fm = FileManager.default
        guard fm.fileExists(atPath: marker.path) else { return false }
        if let attrs = try? fm.attributesOfItem(atPath: marker.path),
           let modDate = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(modDate) > maxAge {
            try? fm.removeItem(at: marker)
            return false
        }
        return true
    }

    nonisolated static func canStartBackgroundWrapper(in wrapperDir: URL) -> Bool {
        !isLoginSessionActive(in: wrapperDir)
    }

    nonisolated static func dataDiskFingerprint(at url: URL) -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path),
              let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return "\(size.int64Value)|\(Int64(mtime.timeIntervalSince1970))|\(digest)"
    }

    /// Verifies that an Apple login truly succeeded:
    /// 1) The login script did not report failure;
    /// 2) `qemu/data.img` was genuinely written/updated during the login session;
    /// 3) `/status` reported `code == 0` with at least one valid 2-letter storefront region.
    nonisolated static func evaluateLoginOutcome(
        scriptResult: String?,
        beforeFingerprint: String?,
        afterFingerprint: String?,
        statusReady: Bool,
        regions: [String]
    ) -> Result<String, LoginVerificationError> {
        if let scriptResult {
            let lines = scriptResult.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if lines.contains(where: { $0.lowercased().hasPrefix("status=failed") }) {
                let reason = lines.first(where: { $0.lowercased().hasPrefix("reason=") })
                    .map { String($0.dropFirst("reason=".count)).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                return .failure(.scriptFailed(reason))
            }
        }
        guard let afterFingerprint, !afterFingerprint.isEmpty, afterFingerprint != beforeFingerprint else {
            return .failure(.dataDiskUnchanged)
        }
        guard statusReady else {
            return .failure(.serviceNotReady)
        }
        let validRegion = regions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .first(where: { $0.count == 2 && $0.allSatisfy(\.isLetter) })
        guard let region = validRegion else {
            return .failure(.missingRegion)
        }
        return .success(region)
    }

    /// Removes only Apple login disk & session markers inside `wrapperDir`,
    /// never touching downloaded audio libraries or user config.yaml.
    nonisolated static func purgeLoginSessionFiles(in wrapperDir: URL) {
        let fm = FileManager.default
        let targets = [
            wrapperDir.appendingPathComponent("qemu/data.img"),
            wrapperDir.appendingPathComponent("qemu/data.img.previous"),
            loginSessionActiveFile(in: wrapperDir),
            loginSessionResultFile(in: wrapperDir),
            loginSessionLogFile(in: wrapperDir)
        ]
        for target in targets where fm.fileExists(atPath: target.path) {
            try? fm.removeItem(at: target)
        }
    }

    @Published private(set) var clearingAppleLogin = false

    /// Signs out of the local Apple download service by wiping `qemu/data.img`
    /// and cached storefront state, then installing a fresh blank ext4 data disk
    /// so the user can sign in cleanly without re-downloading the 157 MB pack.
    /// Downloaded music and config.yaml are never touched.
    func clearAppleLoginData() {
        guard !clearingAppleLogin, !busy, !importing else { return }
        clearingAppleLogin = true
        appleLoginPoll?.cancel()
        wrapperWarmupTask?.cancel()
        stopAppleServiceForLogin()
        Self.purgeLoginSessionFiles(in: wrapperDir)
        wrapperReady = false
        wrapperStarting = false
        accountStorefront = nil
        appleServiceSeenReady = false
        preferences.removeObject(forKey: "appleAccountStorefront")
        preferences.removeObject(forKey: "appleServiceWasReady")
        connectionDetail = "已清除登录数据，正在重置空白登录盘…"
        appleLoginNote = "已清除本地 Apple 登录数据（已下载曲库与配置均保留），正在重置空白登录盘…"
        log("已退出 Apple 登录并清除本地登录数据盘与会话缓存（曲库与配置保留）。")
        let targetWrapper = wrapperDir
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.installBlankDataDisk(into: targetWrapper)
                self.clearingAppleLogin = false
                self.connectionDetail = "已退出登录；点击「登录 Apple 账号」重新授权"
                self.appleLoginNote = "登录数据已清除且空白登录盘已就绪，现在可以点击「登录 Apple 账号」重新登录。"
                self.log("空白登录盘已重置就绪，可重新登录 Apple 账号。")
                await self.checkService()
            } catch {
                self.clearingAppleLogin = false
                self.connectionDetail = "已清除旧登录数据；重置空白盘失败"
                self.appleLoginNote = "已清除旧登录数据，但空白登录盘重置失败（\(error.localizedDescription)）。可点「重新安装组件」补齐。"
                self.log("空白登录盘重置失败：\(error.localizedDescription)")
                await self.checkService()
            }
        }
    }

    private func installBlankDataDisk(into targetWrapper: URL) async throws {
        let fm = FileManager.default
        let diskURL = URL(string: "https://github.com/ZexinLiu725/music-bridge/releases/download/data-disk-1/data-blank-ext4.img")!
        let expectedDiskSHA256 = "e0dae2a6949cf215aec143a896fc9dcb3b6c6c923f68327056f6799b2fcc9abb"
        let (diskDownloaded, diskResponse) = try await URLSession.shared.download(from: diskURL)
        guard (diskResponse as? HTTPURLResponse)?.statusCode == 200 else {
            throw NSError(domain: "MusicBridge", code: 6, userInfo: [NSLocalizedDescriptionKey: "空白登录数据盘下载失败（服务器没有返回文件）"])
        }
        let diskDigest = try sha256Hex(of: diskDownloaded)
        guard diskDigest == expectedDiskSHA256 else {
            throw NSError(domain: "MusicBridge", code: 7, userInfo: [NSLocalizedDescriptionKey: "空白登录数据盘校验不通过，已放弃安装"])
        }
        let qemuDir = targetWrapper.appendingPathComponent("qemu", isDirectory: true)
        try fm.createDirectory(at: qemuDir, withIntermediateDirectories: true)
        let blank = qemuDir.appendingPathComponent("data.img")
        if fm.fileExists(atPath: blank.path) { try fm.removeItem(at: blank) }
        try fm.moveItem(at: diskDownloaded, to: blank)
    }

    /// Opens a Terminal window running the wrapper's interactive login
    /// script: Apple ID, password and any 2FA code are typed into the
    /// terminal and go only to Apple — the app never sees or stores
    /// them. While `.login-session.active` is present, no background
    /// wrapper VM may start (preventing data.img write-lock / port 12340 races).
    /// After the Terminal login finishes, the poll verifies script exit,
    /// fresh `data.img` write, and `/status` readiness with a valid region.
    func openAppleLogin() {
        guard FileManager.default.fileExists(atPath: wrapperDir.appendingPathComponent("login-local.sh").path) else {
            appleLoginNote = "没找到登录组件：先到设置页点「一键备齐组件」，等它装好再回来点登录。"
            fail("找不到登录脚本", "登录组件还没装好：先到设置页点「一键备齐组件」。")
            return
        }
        guard dataDiskValid() else {
            appleLoginNote = "登录数据盘还没备好：先到设置页点「一键备齐组件」，等它装好再回来点登录。"
            fail("登录数据盘还没备好", "先到设置页点「一键备齐组件」，装好后回来点登录。")
            return
        }
        appleLoginPoll?.cancel()
        wrapperWarmupTask?.cancel()
        stopAppleServiceForLogin()
        wrapperReady = false
        wrapperStarting = false

        let activeMarker = Self.loginSessionActiveFile(in: wrapperDir)
        let resultMarker = Self.loginSessionResultFile(in: wrapperDir)
        let logFile = Self.loginSessionLogFile(in: wrapperDir)
        let dataDiskURL = wrapperDir.appendingPathComponent("qemu/data.img")
        let beforeFingerprint = Self.dataDiskFingerprint(at: dataDiskURL)
        try? FileManager.default.removeItem(at: resultMarker)
        try? FileManager.default.removeItem(at: logFile)
        try? "\(Int(Date().timeIntervalSince1970))\n".write(to: activeMarker, atomically: true, encoding: .utf8)

        let commandURL = wrapperDir.appendingPathComponent("login-apple.command")
        let script = """
        #!/bin/zsh
        cd "\(wrapperDir.path)"
        ACTIVE_FILE=".login-session.active"
        RESULT_FILE=".login-session.result"
        LOG_FILE=".login-session.log"
        cleanup() {
          rm -f "$ACTIVE_FILE"
        }
        trap cleanup EXIT
        rm -f "$RESULT_FILE" "$LOG_FILE"
        echo "接下来在这个窗口里完成 Apple 登录，一共三步："
        echo "1）输入 Apple ID，按回车；"
        echo "2）输入密码，按回车（输密码时屏幕上不会显示字符，这是正常的）；"
        echo "3）如果 Apple 要二次验证，把受信任设备或手机短信收到的验证码输入这里，按回车（请在 60 秒内输入）。"
        echo ""
        ./login-local.sh 2>&1 | tee "$LOG_FILE"
        LOGIN_EXIT=${pipestatus[1]}
        FAIL_REASON=""
        if [[ "$LOGIN_EXIT" -ne 0 ]]; then
          FAIL_REASON="登录进程异常退出（代码 $LOGIN_EXIT）"
        elif grep -Eiq 'Failed to get "write" lock|host forwarding|Address already in use' "$LOG_FILE"; then
          FAIL_REASON="本地登录服务端口或数据盘被占用，请关闭残留服务后重试"
        elif grep -Eiq '2FA code timeout' "$LOG_FILE"; then
          FAIL_REASON="二次验证超时（超过 60 秒未输入验证码）"
        elif grep -Eiq 'auth failed|invalid password|incorrect password|LOGIN_DENIED|failed to cache account info|data disk mount failed' "$LOG_FILE"; then
          FAIL_REASON="Apple 账号验证未通过（请检查账号、密码、验证码或网络）"
        fi
        echo ""
        if [[ -n "$FAIL_REASON" ]]; then
          printf "status=failed\\nreason=%s\\n" "$FAIL_REASON" > "$RESULT_FILE"
          echo "❌ 登录未成功：$FAIL_REASON"
          echo "请核对上方输出后重新在 Music Bridge 中点击「登录 Apple 账号」重试。"
        else
          printf "status=ok\\n" > "$RESULT_FILE"
          echo "✅ 登录步骤已提交，请回到 Music Bridge 等待本地会话核验通过。"
        fi
        """
        do {
            try script.write(to: commandURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: commandURL.path)
        } catch {
            try? FileManager.default.removeItem(at: activeMarker)
            appleLoginNote = "登录脚本创建失败：\(error.localizedDescription)"
            fail("登录窗口没能打开", error.localizedDescription)
            return
        }
        guard NSWorkspace.shared.open(commandURL) else {
            try? FileManager.default.removeItem(at: activeMarker)
            appleLoginNote = "登录窗口没能打开。重启软件后再点一次「登录 Apple 账号」。"
            fail("登录窗口没能打开", "系统未能打开 login-apple.command。")
            return
        }
        appleLoginNote = "登录窗口已打开：在那个窗口里输 Apple ID 和密码（输密码时屏幕不显示字符，是正常的）；若需二次验证，请在 60 秒内把验证码输回窗口。登录期间后台服务已暂停以防冲突，完成后这里会自动核验。"
        log("已打开登录窗口（已锁定后台服务避免抢占 data.img 与 12340 端口）；等待完成账号与二次验证。")
        let currentWrapperDir = wrapperDir
        appleLoginPoll = Task { [weak self] in
            // Phase 1: Wait strictly until the Terminal login script exits
            // (`.login-session.active` is removed). NEVER start background wrapper during Phase 1.
            for _ in 0..<360 {
                guard let self, !Task.isCancelled, !self.shutDown else { return }
                if !Self.isLoginSessionActive(in: currentWrapperDir) { break }
                try? await Task.sleep(for: .seconds(2))
            }
            guard let self, !Task.isCancelled, !self.shutDown else { return }
            if Self.isLoginSessionActive(in: currentWrapperDir) {
                self.appleLoginNote = "登录窗口等待超时，请确认窗口是否已完成或重新点击「登录 Apple 账号」。"
                self.log("登录窗口等待超时。")
                return
            }

            // Phase 2: Inspect login script result and verify `data.img` actually changed.
            let scriptResult = try? String(contentsOf: resultMarker, encoding: .utf8)
            let afterFingerprint = await Task.detached(priority: .utility) {
                Self.dataDiskFingerprint(at: dataDiskURL)
            }.value
            guard !Task.isCancelled, !self.shutDown else { return }

            let precheck = Self.evaluateLoginOutcome(
                scriptResult: scriptResult,
                beforeFingerprint: beforeFingerprint,
                afterFingerprint: afterFingerprint,
                statusReady: true,
                regions: ["xx"]
            )
            if case .failure(let err) = precheck {
                let message = "登录未完成：\(err.localizedDescription)。请重新点击「登录 Apple 账号」重试。"
                self.appleLoginNote = message
                self.connectionDetail = "登录未完成，请重试"
                self.log(message)
                return
            }

            // Phase 3: Start wrapper-lite cleanly and verify `/status` returns code == 0 + valid region.
            self.appleLoginNote = "已检测到登录数据写入，正在启动本地服务并核验账号地区…"
            self.ensureAppleServiceRunning()
            for _ in 0..<24 {
                guard !Task.isCancelled, !self.shutDown else { return }
                await self.checkService()
                let regions = self.accountStorefront.map { [$0] } ?? []
                let verified = Self.evaluateLoginOutcome(
                    scriptResult: scriptResult,
                    beforeFingerprint: beforeFingerprint,
                    afterFingerprint: afterFingerprint,
                    statusReady: self.wrapperReady,
                    regions: regions
                )
                if case .success(let region) = verified {
                    self.appleLoginNote = nil
                    self.log("Apple 登录核验通过（\(region.uppercased()) 区），下载服务已就绪。")
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
            let finalMsg = "登录未确认通过：服务启动后未返回有效授权状态或账号地区。建议点「退出登录 / 清除登录数据」后重新登录。"
            self.appleLoginNote = finalMsg
            self.connectionDetail = "登录核验未通过"
            self.log(finalMsg)
        }
    }

    /// True while any wrapper VM (download service or login) is up.
    private func isWrapperQemuRunning() -> Bool {
        DownloaderRunner.isWrapperProcessRunning()
    }

    /// Starts the local wrapper service when it is not already running,
    /// so a fresh login gets picked up without waiting for a download.
    /// A service the downloader started itself is left alone — the
    /// status probe sees it first.
    private func configuredProxy() -> String? {
        let configURL = root.appendingPathComponent("config.yaml")
        guard let config = try? String(contentsOf: configURL, encoding: .utf8) else { return nil }
        return DownloadLoopGuard.configProxy(from: config)
    }

    private func ensureAppleServiceRunning() {
        guard Self.canStartBackgroundWrapper(in: wrapperDir) else { return }
        if appleServiceProcess?.isRunning == true { return }
        if isWrapperQemuRunning() { return }
        let startScript = wrapperDir.appendingPathComponent("start-local.sh")
        guard FileManager.default.fileExists(atPath: startScript.path) else { return }
        let proxy = configuredProxy()
        let spec = DownloaderRunner.wrapperLaunchSpec(launcherPath: startScript.path, proxy: proxy)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: spec.executable)
        process.arguments = spec.arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            appleServiceProcess = process
            if let proxy {
                log("本地下载服务已透传代理配置：\(DownloadLoopGuard.sanitizedProxySummary(proxy))")
            }
        } catch {
            log("解密服务启动失败：\(error.localizedDescription)")
        }
    }

    /// Downloads the pristine components pack (downloader + wrapper,
    /// no login state) from the project's GitHub release and lays it
    /// down where the rest of the app expects it, so a fresh install
    /// needs no manual file hunting. The pack's SHA-256 is pinned in
    /// the source; a mismatch aborts before anything is moved. An
    /// existing login state (qemu/data.img) is preserved across a
    /// re-provision.
    /// One-time relocation of components installed by older builds,
    /// which kept them inside the project folder. Copies — never moves —
    /// the downloader and the wrapper (including the login state in
    /// qemu/data.img) into componentsRoot. The originals stay in place
    /// as a fallback; they are simply no longer used.
    private var componentsMigrationDone = false
    private func migrateComponentsIfNeeded() {
        guard !componentsMigrationDone else { return }
        componentsMigrationDone = true
        let fm = FileManager.default
        let newAmdl = componentsRoot.appendingPathComponent("amdl")
        let legacyAmdl = root.appendingPathComponent("amdl")
        let legacyWrapper = root.appendingPathComponent("work/wrapper-lite-macos")
        let needAmdl = !fm.isExecutableFile(atPath: newAmdl.path) && fm.fileExists(atPath: legacyAmdl.path)
        let needWrapper = !fm.fileExists(atPath: wrapperDir.appendingPathComponent("start-local.sh").path)
            && fm.fileExists(atPath: legacyWrapper.appendingPathComponent("start-local.sh").path)
        guard needAmdl || needWrapper else { return }
        do {
            try fm.createDirectory(at: componentsRoot.appendingPathComponent("work", isDirectory: true), withIntermediateDirectories: true)
            if needAmdl { try fm.copyItem(at: legacyAmdl, to: newAmdl) }
            if needWrapper { try fm.copyItem(at: legacyWrapper, to: wrapperDir) }
            log("已把下载组件搬到固定位置（个人文件夹里的 Library/Application Support/MusicBridge），旧位置的原件保留未动。")
        } catch {
            log("组件搬迁没成功（可以到设置页重新点「一键备齐组件」）：\(error.localizedDescription)")
        }
    }

    func provisionComponents() {
        guard !provisioning else { return }
        // Components live in a fixed folder under Application Support
        // (see componentsRoot), so setup no longer depends on where the
        // app itself was put. Make sure the folder exists before the
        // download starts; if even that fails, something is deeply off
        // with the home directory — say so in plain words.
        do {
            try FileManager.default.createDirectory(at: componentsRoot.appendingPathComponent("work", isDirectory: true), withIntermediateDirectories: true)
        } catch {
            appleLoginNote = "组件文件夹建不出来：\(error.localizedDescription)。把这行字截图发给作者看看。"
            log("一键备齐组件已取消：组件文件夹创建失败。")
            return
        }
        provisioning = true
        provisionProgress = 0
        appleLoginNote = hasComponentResumeData ? "正在从断点续传组件包…" : "正在下载组件包…"
        provisionTask?.cancel()
        provisionTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.downloadAndInstallComponents()
                if !self.ffmpegAvailable {
                    self.appleLoginNote = "主组件已装好，正在自动补装音频处理工具 ffmpeg…"
                    do {
                        try await self.downloadAndInstallFFmpeg()
                    } catch {
                        self.ffmpegInstallNote = "自动补装未完成（\(error.localizedDescription)），可随时点「一键安装 ffmpeg」重试。"
                        self.log("主组件已安装完成，但自动补装 ffmpeg 失败：\(error.localizedDescription)")
                    }
                }
                self.provisioning = false
                self.provisionProgress = 1
                self.hasComponentResumeData = false
                self.appleLoginNote = "组件已就绪，现在可登录 Apple 账号。"
                self.log("组件包已下载并安装完成。")
                await self.checkService()
            } catch is CancellationError {
                self.provisioning = false
                self.appleLoginNote = "已暂停下载，进度已保存，随时可继续续传。"
                self.log("组件下载已暂停（断点已保留）。")
            } catch {
                self.provisioning = false
                self.appleLoginNote = "下载中断：\(error.localizedDescription)。进度已保留，点一次即可续传。"
                self.log("组件安装失败：\(error.localizedDescription)")
            }
        }
    }

    func cancelProvisioning() {
        guard provisioning else { return }
        let resumeFile = componentsResumeFile
        if let task = activeProvisionDownload {
            task.cancel { data in
                if let data, !data.isEmpty {
                    try? FileManager.default.createDirectory(at: resumeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: resumeFile, options: .atomic)
                }
            }
            activeProvisionDownload = nil
        }
        provisionTask?.cancel()
        provisioning = false
        hasComponentResumeData = FileManager.default.fileExists(atPath: resumeFile.path)
        appleLoginNote = "已暂停下载，随时可从断点继续。"
    }

    private var componentsResumeFile: URL {
        componentsRoot.appendingPathComponent("work/components-pack.resume")
    }

    private func downloadAndInstallComponents() async throws {
        let packURL = URL(string: "https://github.com/ZexinLiu725/music-bridge/releases/download/components-6/music-bridge-components.zip")!
        let expectedSHA256 = "a481036133168c6001704e0c9ee05f17cef3662308a283fb58ccf102bdc39b5a"
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("music-bridge-components-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let zipURL = staging.appendingPathComponent("components.zip")
        let (downloaded, response) = try await downloadPackWithProgress(from: packURL)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 || status == 206 else {
            throw NSError(domain: "MusicBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "组件包下载失败（HTTP \(status)）"])
        }
        try fm.moveItem(at: downloaded, to: zipURL)
        try? fm.removeItem(at: componentsResumeFile)
        hasComponentResumeData = false
        provisionProgress = 0.92
        appleLoginNote = "下载完成，正在校验 SHA-256 并解压…"
        if !expectedSHA256.isEmpty, expectedSHA256 != "COMPONENTS_SHA256_PLACEHOLDER" {
            let digest = try sha256Hex(of: zipURL)
            guard digest == expectedSHA256 else {
                throw NSError(domain: "MusicBridge", code: 2, userInfo: [NSLocalizedDescriptionKey: "组件包校验不通过，已放弃安装"])
            }
        }
        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw NSError(domain: "MusicBridge", code: 3, userInfo: [NSLocalizedDescriptionKey: "组件包解压失败"])
        }
        let packedAmdl = extracted.appendingPathComponent("amdl")
        let packedDylib = extracted.appendingPathComponent("libtemari.dylib")
        let packedWrapper = extracted.appendingPathComponent("wrapper-lite-macos")
        guard fm.fileExists(atPath: packedAmdl.path), fm.fileExists(atPath: packedDylib.path), fm.fileExists(atPath: packedWrapper.path) else {
            throw NSError(domain: "MusicBridge", code: 4, userInfo: [NSLocalizedDescriptionKey: "组件包内容不完整"])
        }
        let targetAmdl = componentsRoot.appendingPathComponent("amdl")
        if fm.fileExists(atPath: targetAmdl.path) { try fm.removeItem(at: targetAmdl) }
        try fm.copyItem(at: packedAmdl, to: targetAmdl)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: targetAmdl.path)
        // The downloader loads its decryption library from beside its
        // own executable; without this copy the pack's library never
        // reaches the components folder and every Apple download dies
        // with a Temari library error on any machine but the builder's.
        let targetDylib = componentsRoot.appendingPathComponent("libtemari.dylib")
        if fm.fileExists(atPath: targetDylib.path) { try fm.removeItem(at: targetDylib) }
        try fm.copyItem(at: packedDylib, to: targetDylib)
        let workDir = componentsRoot.appendingPathComponent("work", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        // Install architecture-matched podkit 0.6.0 (podkit-arm64 / podkit-x64,
        // fallback to plain podkit) so fresh GitHub users get native iPod support.
        let installedPodkit = try Self.installPodkit(from: extracted, into: componentsRoot)
        log("已安装原生写入引擎 podkit（\(Self.currentArchitecturePodkitName())）→ \(installedPodkit.path)")
        let targetWrapper = workDir.appendingPathComponent("wrapper-lite-macos", isDirectory: true)
        let savedData = staging.appendingPathComponent("saved-data", isDirectory: true)
        try fm.createDirectory(at: savedData, withIntermediateDirectories: true)
        let liveData = targetWrapper.appendingPathComponent("qemu/data.img")
        let liveDataPrev = targetWrapper.appendingPathComponent("qemu/data.img.previous")
        // Only a disk the guest can actually mount (ext4) counts as
        // login state worth preserving; an unformatted placeholder
        // holds nothing and is replaced below.
        let hadData = isExt4Disk(at: liveData)
        if hadData { try fm.copyItem(at: liveData, to: savedData.appendingPathComponent("data.img")) }
        if fm.fileExists(atPath: liveDataPrev.path) { try? fm.copyItem(at: liveDataPrev, to: savedData.appendingPathComponent("data.img.previous")) }
        if fm.fileExists(atPath: targetWrapper.path) { try fm.removeItem(at: targetWrapper) }
        try fm.copyItem(at: packedWrapper, to: targetWrapper)
        if hadData {
            let qemuDir = targetWrapper.appendingPathComponent("qemu", isDirectory: true)
            try fm.copyItem(at: savedData.appendingPathComponent("data.img"), to: qemuDir.appendingPathComponent("data.img"))
            let prev = savedData.appendingPathComponent("data.img.previous")
            if fm.fileExists(atPath: prev.path) { try? fm.copyItem(at: prev, to: qemuDir.appendingPathComponent("data.img.previous")) }
        } else {
            // The pack deliberately ships without a data disk (the
            // disk is what holds the login state), so a fresh install
            // has none and the login VM dies with "No such file or
            // directory". A plain empty file is not enough either:
            // the guest mounts the disk as ext4, so an unformatted
            // disk fails the mount and the login evaporates when
            // the login VM exits. Install the project's blank ext4
            // disk image instead — formatted, with no account on it.
            appleLoginNote = "组件已装好，正在下载空白登录数据盘…"
            try await installBlankDataDisk(into: targetWrapper)
        }
        try? (Self.expectedComponentPackVersion + "\n")
            .write(to: Self.componentVersionFile(in: componentsRoot), atomically: true, encoding: .utf8)
    }

    func installFFmpegPack() {
        guard !installingFFmpeg, !provisioning else { return }
        installingFFmpeg = true
        ffmpegInstallNote = "正在下载独立轻量包 ffmpeg…"
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.downloadAndInstallFFmpeg()
                self.installingFFmpeg = false
                self.ffmpegMissing = !self.ffmpegAvailable
                self.ffmpegInstallNote = nil
                await self.checkService()
            } catch {
                self.installingFFmpeg = false
                self.ffmpegMissing = !self.ffmpegAvailable
                self.ffmpegInstallNote = "安装失败：\(error.localizedDescription)"
                self.log("ffmpeg 安装失败：\(error.localizedDescription)")
            }
        }
    }

    private func downloadAndInstallFFmpeg() async throws {
        let spec = Self.ffmpegPackSpec()
        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("music-bridge-ffmpeg-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let zipURL = staging.appendingPathComponent("ffmpeg-\(spec.archLabel).zip")
        let (downloaded, response) = try await URLSession.shared.download(from: spec.url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw NSError(domain: "MusicBridge", code: 9, userInfo: [NSLocalizedDescriptionKey: "ffmpeg 安装包下载失败（HTTP \(status)）"])
        }
        try fm.moveItem(at: downloaded, to: zipURL)
        ffmpegInstallNote = "下载完成，正在校验 SHA-256 并解压…"
        let digest = try sha256Hex(of: zipURL)
        guard digest == spec.sha256 else {
            throw NSError(domain: "MusicBridge", code: 10, userInfo: [NSLocalizedDescriptionKey: "ffmpeg 安装包校验不通过，已放弃安装"])
        }
        let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zipURL.path, extracted.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else {
            throw NSError(domain: "MusicBridge", code: 11, userInfo: [NSLocalizedDescriptionKey: "ffmpeg 安装包解压失败"])
        }
        let installed = try Self.installFFmpeg(from: extracted, into: componentsRoot)
        ffmpegMissing = false
        log("已安装独立音频处理工具 ffmpeg（\(spec.archLabel)）→ \(installed.path)")
    }

    /// Downloads the component pack while reporting progress into the
    /// login note. The pack is about 100 MB and the plain status text
    /// used to sit at "正在下载组件包…" for the whole transfer, which
    /// on a slow connection looks exactly like a hang.
    private func downloadPackWithProgress(from url: URL) async throws -> (URL, URLResponse) {
        let resumeFile = componentsResumeFile
        let resumeData = try? Data(contentsOf: resumeFile)
        return try await withCheckedThrowingContinuation { continuation in
            let handler: @Sendable (URL?, URLResponse?, Error?) -> Void = { [weak self] location, response, error in
                if let error {
                    let nsError = error as NSError
                    if let saved = nsError.userInfo[NSURLSessionDownloadTaskResumeData] as? Data, !saved.isEmpty {
                        try? FileManager.default.createDirectory(at: resumeFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? saved.write(to: resumeFile, options: .atomic)
                        Task { @MainActor in self?.hasComponentResumeData = true }
                    }
                    continuation.resume(throwing: error)
                    return
                }
                guard let location, let response else {
                    continuation.resume(throwing: NSError(domain: "MusicBridge", code: 5, userInfo: [NSLocalizedDescriptionKey: "组件包下载失败（服务器未返回文件）"]))
                    return
                }
                let kept = FileManager.default.temporaryDirectory.appendingPathComponent("music-bridge-pack-\(UUID().uuidString).zip")
                do {
                    try FileManager.default.moveItem(at: location, to: kept)
                    continuation.resume(returning: (kept, response))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            let task: URLSessionDownloadTask
            if let resumeData, !resumeData.isEmpty {
                task = URLSession.shared.downloadTask(withResumeData: resumeData, completionHandler: handler)
            } else {
                task = URLSession.shared.downloadTask(with: url, completionHandler: handler)
            }
            let observation = task.progress.observe(\.fractionCompleted, options: [.new]) { [weak self] progress, _ in
                let fraction = min(0.9, max(0, progress.fractionCompleted * 0.9))
                let percent = Int(progress.fractionCompleted * 100)
                let doneMB = Double(progress.completedUnitCount) / 1_048_576
                let totalMB = Double(progress.totalUnitCount) / 1_048_576
                Task { @MainActor [weak self] in
                    guard let self, self.provisioning else { return }
                    self.provisionProgress = fraction
                    if totalMB > 1 {
                        self.appleLoginNote = String(format: "正在下载组件包… %.1f / %.1f MB（%d%%）", doneMB, totalMB, percent)
                    } else {
                        self.appleLoginNote = "正在下载组件包… \(percent)%"
                    }
                }
            }
            activeProvisionDownload = task
            provisionProgressObservation = observation
            task.resume()
        }
    }

    private func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func startOrStop() {
        guard !importing, !loadingLocalState, !shutDown else { return }
        if busy { stop(); return }
        guard let platform = PlaylistSource.identify(source) else {
            fail("链接暂不识别", "可粘贴网易云、QQ 音乐、酷狗歌单链接、网易云专辑链接，以及网易云和 Apple Music 的单曲链接、Apple Music 专辑与公开歌单链接。")
            return
        }
        busy = true; failed = false; percent = 0; completed = 0; skipped = 0; queue = nil
        generation = UUID()
        let session = generation
        guard let link = PlaylistSource.extractURL(source) else { return }
        let text = link.absoluteString
        pendingPlaylist = nil
        downloadIssue = nil
        downloadJob = nil
        neteasePrefetchNotes = [:]
        jobCurrentIndex = nil
        consecutiveHardFailures = 0
        consecutiveWrapperSession500Count = 0
        phase = "正在准备"; taskTitle = "正在读取歌单"; taskDetail = "准备下载，完成后由你决定何时导入"
        workflow = Task { [self] in
            do {
                var earlySnapshotTaken = false
                if platform != .apple {
                    let export = try await GoMusicClient().exportPlaylist(url: text)
                    try Task.checkCancellation()
                    guard session == generation else { return }
                    guard let resolvedSelection = export.playlist else { throw PlaylistLibraryError.invalidPlaylist }
                    source = resolvedSelection.sourceURL.absoluteString
                    queue = export.count; phase = "正在匹配"; taskTitle = "正在匹配 Apple Music"
                    if var resumed = DownloadJobStore(root: root).load(id: resolvedSelection.id), resumed.finishedAt == nil {
                        // Pick up an interrupted job for this playlist: songs
                        // already on disk stay downloaded, the rest go back to
                        // pending (bounded by the attempt cap) and catalog
                        // matching is not repeated.
                        var pendingCount = 0
                        for index in resumed.entries.indices {
                            switch resumed.entries[index].state {
                            case .downloading:
                                resumed.entries[index].state = .pending; pendingCount += 1
                            case .failed, .timedOut:
                                if resumed.entries[index].attempts < 3 {
                                    resumed.entries[index].state = .pending; pendingCount += 1
                                }
                            case .pending:
                                pendingCount += 1
                            case .downloaded, .skipped:
                                break
                            }
                        }
                        if pendingCount > 0 {
                            downloadJob = resumed
                            pendingPlaylist = export.playlist
                            pendingPlaylist?.tracks = resumed.entries
                                .filter { $0.url != nil }
                                .map { PlaylistSong(title: $0.title, artist: $0.artist, album: $0.album) }
                            skipped = resumed.entries.filter { $0.state == .skipped }.count
                            queue = resumed.entries.filter { $0.url != nil }.count
                            let doneCount = resumed.entries.filter { $0.state == .downloaded }.count
                            persistJob()
                            refreshReviewable()
                            log("恢复未完成的下载任务：已完成 \(doneCount) 首，继续剩余 \(pendingCount) 首。")
                        }
                    }
                    if downloadJob == nil {
                        if accountStorefront == nil, usesSystemDeviceProvider, !componentsMissing, dataDiskValid() {
                            if wrapperWarmupTask == nil && !wrapperReady {
                                warmupWrapperInBackground()
                            }
                            if let warmup = wrapperWarmupTask {
                                phase = "正在识别账号地区"
                                taskDetail = "首次启动正在读取 Apple 账号所属地区（约 10–15 秒）…"
                                await warmup.value
                                try Task.checkCancellation()
                                guard session == generation else { return }
                                phase = "正在匹配"
                                taskTitle = "正在匹配 Apple Music"
                            }
                        }
                        let configuredStorefront = (try? String(contentsOf: root.appendingPathComponent("config.yaml"), encoding: .utf8))
                            .flatMap(DownloadLoopGuard.configStorefront(from:))
                        let activeStorefront = accountStorefront ?? configuredStorefront ?? "cn"
                        if activeStorefront != "cn" {
                            log("按 \(activeStorefront.uppercased()) 区曲库匹配（华语曲目自动启用国际中文 + ISRC 精准映射）。")
                        }
                        let result: CatalogMatchResult
                        do {
                            result = try await AppleMusicCatalogClient(storefront: activeStorefront).match(export: export) { [weak self] current, total in
                                guard let self, self.generation == session else { return }
                                self.taskDetail = "正在匹配 · \(current) / \(total)"
                            }
                        } catch AppleMusicCatalogError.noMatches {
                            let canFallbackToNetease = platform == .netease
                                && (fallbackEnabled || downloadStrategy == .neteaseFirst)
                                && resolvedSelection.tracks.contains(where: { $0.neteaseID != nil })
                            if canFallbackToNetease {
                                log("Apple Music 曲库未收录该曲目，自动切换网易云备用源直下。")
                                let allSkipped = resolvedSelection.tracks.map { CatalogTrackQuery(title: $0.title, artist: $0.artist) }
                                result = CatalogMatchResult(urls: [], matched: 0, skipped: allSkipped, tracks: [], matchedQueries: [], reviews: [])
                            } else {
                                let sample = resolvedSelection.tracks.first.map {
                                    $0.artist.isEmpty ? "《\($0.title)》" : "《\($0.title)》（\($0.artist)）"
                                } ?? "所选曲目"
                                let hint = platform == .netease
                                    ? "该曲目可能为网易云独有或用户自传音频；可在「设置 → 音质与通道」开启网易云备用源补下后重试。"
                                    : "Apple Music \(activeStorefront.uppercased()) 区曲库中未找到可匹配的正版录音。"
                                throw NSError(domain: "MusicBridge", code: 404, userInfo: [
                                    NSLocalizedDescriptionKey: "Apple Music 曲库未收录 \(sample)。\(hint)"
                                ])
                            }
                        }
                        try Task.checkCancellation()
                        guard session == generation else { return }
                        skipped = result.skipped.count
                        pendingPlaylist = export.playlist
                        pendingPlaylist?.tracks = result.tracks
                        if !result.skipped.isEmpty { log("跳过 \(result.skipped.count) 首未确认版本的歌曲。") }
                        var entries = zip(result.tracks, result.urls).enumerated().map { offset, pair in
                            // Trace the matched entry back to its source track
                            // via the query that produced it, so the entry
                            // keeps the source-platform ID for direct fetch.
                            let query = offset < result.matchedQueries.count ? result.matchedQueries[offset] : nil
                            let sourceTrack = query.flatMap { q in
                                resolvedSelection.tracks.first { $0.title == q.title && $0.artist == q.artist }
                                    ?? resolvedSelection.tracks.first { $0.title == q.title }
                            }
                            let crossRegionDetail: String? = {
                                guard let q = query,
                                      PlaylistLibrary.normalized(q.title) != PlaylistLibrary.normalized(pair.0.title) else { return nil }
                                return "对应原曲：\(q.displayName)"
                            }()
                            return DownloadJobEntry(title: pair.0.title, artist: pair.0.artist, album: pair.0.album, url: pair.1, state: .pending,
                                                    detail: crossRegionDetail, neteaseID: sourceTrack?.neteaseID, platformID: pair.0.platformID)
                        }
                        entries += result.skipped.map { query in
                            let review = result.reviews.first { $0.query.title == query.title && $0.query.artist == query.artist }
                            let sourceTrack = resolvedSelection.tracks.first { $0.title == query.title && $0.artist == query.artist }
                                ?? resolvedSelection.tracks.first { $0.title == query.title }
                            return DownloadJobEntry(title: query.title, artist: query.artist, state: .skipped,
                                                    detail: review.map { "未确认版本（\($0.reason)）" } ?? "匹配阶段未确认版本",
                                                    review: review.map {
                                                        DownloadJobReview(title: $0.candidateTitle, artist: $0.candidateArtist,
                                                                          album: $0.candidateAlbum, url: $0.candidateURL,
                                                                          durationMs: $0.candidateDurationMs, score: $0.score,
                                                                          reason: $0.reason)
                                                    },
                                                    neteaseID: sourceTrack?.neteaseID, platformID: sourceTrack?.platformID)
                        }
                        downloadJob = DownloadJob(id: resolvedSelection.id, name: resolvedSelection.name,
                                                  sourceURL: text, createdAt: Date(), updatedAt: Date(), entries: entries)
                        queue = result.urls.count
                        persistJob()
                        refreshReviewable()
                        if downloadStrategy == .neteaseFirst {
                            if platform == .netease, neteaseCookieHeader != nil {
                                // Snapshot before fetching: wrap-up diffs the
                                // folder against this baseline, so anything
                                // fetched now must postdate it to be counted.
                                let fetchService = importer
                                let fetchDirectory = root
                                let earlyScan = Task.detached(priority: .utility) { fetchService.snapshotAudioFiles(in: fetchDirectory) }
                                let earlyFiles = await withTaskCancellationHandler(operation: { await earlyScan.value }, onCancel: { earlyScan.cancel() })
                                try Task.checkCancellation()
                                guard session == generation else { return }
                                snapshot = earlyFiles
                                earlySnapshotTaken = true
                                await prefetchNetease(session: session, selection: resolvedSelection)
                            } else {
                                log(platform == .netease ? "网易云优先未生效：尚未登录网易云，本次按 Apple 优先下载。" : "网易云优先仅对网易云歌单生效，本次按 Apple 优先下载。")
                            }
                        }
                    }
                } else {
                    if accountStorefront == nil, usesSystemDeviceProvider, !componentsMissing, dataDiskValid() {
                        if wrapperWarmupTask == nil && !wrapperReady {
                            warmupWrapperInBackground()
                        }
                        if let warmup = wrapperWarmupTask {
                            phase = "正在识别账号地区"
                            taskDetail = "首次启动正在读取 Apple 账号所属地区（约 10–15 秒）…"
                            await warmup.value
                            try Task.checkCancellation()
                            guard session == generation else { return }
                        }
                    }
                    let isSong = PlaylistSource.isAppleSongURL(link)
                    let isAlbum = PlaylistSource.isAppleAlbumURL(link)
                    downloadJob = DownloadJob(id: "apple-\(UUID().uuidString)", name: isSong ? "Apple Music 单曲" : (isAlbum ? "Apple Music 专辑" : "Apple Music 歌单"),
                                              sourceURL: text, createdAt: Date(), updatedAt: Date(),
                                              entries: [DownloadJobEntry(title: isSong ? "单曲" : (isAlbum ? "专辑" : "歌单"), artist: "", url: text, state: .pending)])
                    queue = 1
                    persistJob()
                }
                try Task.checkCancellation()
                guard session == generation else { return }
                try applyDownloadSettings()
                let service = importer
                let directory = root
                let scan = Task.detached(priority: .utility) { service.snapshotAudioFiles(in: directory) }
                let files = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
                try Task.checkCancellation()
                guard session == generation else { return }
                if !earlySnapshotTaken { snapshot = files }
                phase = "正在连接"; taskTitle = "正在准备下载"
                taskDetail = "正在检查本地下载服务和登录状态"
                log("正在准备本地下载服务。")
                log("音质：\(quality.title)；实际规格以曲目提供的音源为准。")
                startNextJobSong(session: session)
            } catch {
                guard !Task.isCancelled, session == generation else { return }
                fail("下载没有完成", error.localizedDescription)
            }
        }
    }

    func stop() {
        guard !importing, !shutDown else { return }
        generation = UUID(); workflow?.cancel(); progressMonitor?.cancel(); songWatchdog?.cancel(); runner.stop()
        let cleaned = Self.cleanupStaleTemporaryFiles(in: root)
        if !cleaned.isEmpty {
            log("停止任务并清理了 \(cleaned.count) 个残留临时文件：\(cleaned.map(\.lastPathComponent).joined(separator: "、"))")
        }
        if var job = downloadJob, job.finishedAt == nil {
            for index in job.entries.indices where job.entries[index].state == .downloading {
                job.entries[index].state = .pending
            }
            job.updatedAt = Date()
            downloadJob = job
            persistJob()
        }
        jobCurrentIndex = nil
        busy = false; phase = "已停止"; taskTitle = "任务已停止"
        taskDetail = "已下载文件保留在电脑中"; log("任务已停止。")
    }

    /// Stock downloader configuration, written out when a fresh
    /// install has no config.yaml yet. Downloads read their settings
    /// from that file, and it used to be placed by hand during
    /// development, so a machine that only ever ran the released app
    /// has none and every download dies with "no such file". An
    /// existing config.yaml is never overwritten.
    private static let defaultDownloaderConfig = """
media-user-token: "your-media-user-token"
authorization-token: "your-authorization-token"
language: ""
lrc-extra: ""
lrc-type: "lyrics"
lrc-format: "lrc"
embed-lrc: true
save-lrc-file: false
save-artist-cover: false
save-animated-artwork: false
emby-animated-artwork: false
embed-cover: true
cover-size: 5000x5000
cover-format: jpg
tag-sort-order: true
tag-itunes-id: true
alac-save-folder: AM-DL downloads
atmos-save-folder: AM-DL-Atmos downloads
aac-save-folder: AM-DL-AAC downloads
mv-save-folder: AM-DL-MV downloads
max-memory-limit: 256
lite-server: "http://127.0.0.1:12340"
exit-on-error: false
get-m3u8-mode: hires
aac-type: aac-lc
alac-max: 48000
atmos-max: 2768
limit-max: 200
album-folder-format: "{AlbumName}"
playlist-folder-format: "{PlaylistName}"
song-file-format: "{SongNumer}. {SongName}"
artist-folder-format: "{UrlArtistName}"
explicit-choice : "[E]"
clean-choice : "[C]"
apple-master-choice : "[M]"
use-songinfo-for-playlist: false
dl-albumcover-for-playlist: true
mv-audio-type: atmos
mv-max: 2160
storefront: "cn"
alac-fix: true
convert-after-download: false
convert-format: "flac"
convert-keep-original: false
convert-skip-if-source-matches: true
ffmpeg-path: "ffmpeg"
convert-extra-args: ""
convert-with-metadata: true
convert-warn-lossy-to-lossless: true
convert-skip-lossy-to-lossless: true
convert-check-bad-alac: false
convert-delete-bad-alac: false
proxy: ""
"""

    /// Preserves custom config.yaml (such as user-configured `proxy:` or `storefront:`)
    /// from v8.6 folders when v9.x relocates the working root to `~/MusicBridge`.
    @discardableResult
    nonisolated static func migrateLegacyConfigIfNeeded(to targetRoot: URL, candidates: [URL]) -> URL? {
        let fm = FileManager.default
        let destination = targetRoot.appendingPathComponent("config.yaml")
        guard !fm.fileExists(atPath: destination.path) else { return nil }
        for candidate in candidates where candidate.standardizedFileURL != destination.standardizedFileURL {
            guard fm.fileExists(atPath: candidate.path),
                  let text = try? String(contentsOf: candidate, encoding: .utf8),
                  text.contains("lite-server:"),
                  text.contains("alac-save-folder:") else { continue }
            do {
                try fm.createDirectory(at: targetRoot, withIntermediateDirectories: true)
                try text.write(to: destination, atomically: true, encoding: .utf8)
                return candidate
            } catch {
                continue
            }
        }
        return nil
    }

    @discardableResult
    nonisolated static func migrateLegacyConfigIfNeeded(to targetRoot: URL, bundleURL: URL) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let bundleParent = bundleURL.deletingLastPathComponent()
        let bundleRoot = bundleParent.deletingLastPathComponent()
        var candidates: [URL] = [
            bundleRoot.appendingPathComponent("config.yaml"),
            bundleParent.appendingPathComponent("config.yaml")
        ]
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            candidates.append(appSupport.appendingPathComponent("MusicBridge/config.yaml"))
        }
        candidates += [
            home.appendingPathComponent("Downloads/config.yaml"),
            home.appendingPathComponent("Downloads/stage/config.yaml"),
            home.appendingPathComponent("Desktop/config.yaml")
        ]
        return migrateLegacyConfigIfNeeded(to: targetRoot, candidates: candidates)
    }

    private func applyDownloadSettings() throws {
        let configURL = root.appendingPathComponent("config.yaml")
        if !FileManager.default.fileExists(atPath: configURL.path) {
            if let migratedFrom = Self.migrateLegacyConfigIfNeeded(to: root, bundleURL: Bundle.main.bundleURL) {
                log("已自动迁移旧版配置文件 config.yaml（来自 \(migratedFrom.deletingLastPathComponent().lastPathComponent)）。")
            } else {
                try Self.defaultDownloaderConfig.write(to: configURL, atomically: true, encoding: .utf8)
                log("已自动生成下载配置文件 config.yaml。")
            }
        }
        var config = try String(contentsOf: configURL, encoding: .utf8)
        if let accountStorefront, DownloadLoopGuard.configStorefront(from: config) != accountStorefront {
            config = DownloadConfiguration.settingStorefront(accountStorefront, in: config)
        }
        let withCover = DownloadConfiguration.settingCover(originalCover, in: config)
        // amdl embeds synced lyrics itself when embed-lrc is on; pin it so a
        // hand-edited config cannot silently turn lyric embedding off.
        let finalConfig = DownloadConfiguration.settingEmbedLyrics(true, in: withCover)
        try finalConfig.write(to: configURL, atomically: true, encoding: .utf8)
        if usesSystemDeviceProvider {
            try? FileManager.default.createDirectory(at: componentsRoot, withIntermediateDirectories: true)
            try? finalConfig.write(to: componentsRoot.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        }
    }

    private func receive(_ line: String) {
        guard busy else { return }
        let isBatchAppleList = pendingPlaylist == nil && jobCurrentIndex != nil
        let decrypting = line.localizedCaseInsensitiveContains("decrypting")
        let downloading = line.localizedCaseInsensitiveContains("downloading")
        var percentValue: Double?
        if let range = line.range(of: "(?<![0-9])\\d{1,3}%", options: .regularExpression),
           let value = Double(line[range].dropLast()) {
            percentValue = min(100, max(0, value))
        }
        if line == "wrapper-lite 已就绪" || line == "正在启动 wrapper-lite…" || line.hasPrefix("wrapper-lite 已退出") {
            log(line)
        }
        // Track per-song progress and failures inside whole Apple Music playlists/albums
        // so the Queue page's "跳过与异常" tab shows every skipped/failed song clearly,
        // deduplicating by track ordinal so repeated Track N of M headers NEVER spawn endless duplicate rows.
        var isTrackHeaderLine = false
        var consumedTrackTitleLine = false
        if let range = line.range(of: "Track \\d+ of \\d+", options: .regularExpression) {
            isTrackHeaderLine = true
            let words = line[range].split(separator: " ")
            if let current = Int(words[1]), let total = Int(words[3]) {
                queue = total
                let tail = String(line[range.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: ":： \t\r\n"))
                let isGenericResourceType = tail.isEmpty
                    || tail.caseInsensitiveCompare("songs") == .orderedSame
                    || tail.caseInsensitiveCompare("music-videos") == .orderedSame
                awaitingAppleBatchTrackTitle = isBatchAppleList && isGenericResourceType
                let isNewOrdinal = current != appleBatchCurrentOrdinal
                if isNewOrdinal {
                    loopDetector = DownloadLoopGuard.ProgressLoopDetector()
                    lastDownloadActivity = Date()
                    appleBatchSameTrackRepeats = 0
                    lastLoggedErrorKey = nil
                } else {
                    appleBatchSameTrackRepeats += 1
                }
                if isBatchAppleList, var job = downloadJob {
                    if isNewOrdinal {
                        if let prevIdx = appleBatchTrackIndex, job.entries.indices.contains(prevIdx),
                           job.entries[prevIdx].state == .downloading {
                            if let err = appleBatchTrackError {
                                job.entries[prevIdx].state = appleBatchTrackSkipped ? .skipped : .failed
                                job.entries[prevIdx].detail = err
                            } else {
                                job.entries[prevIdx].state = .downloaded
                                job.entries[prevIdx].detail = "已处理"
                            }
                        }
                        appleBatchCurrentOrdinal = current
                        appleBatchTrackError = nil
                        appleBatchTrackSkipped = false
                    }
                    let trackTitle = isGenericResourceType ? "第 \(current) 首" : tail
                    taskDetail = "正在处理 · \(current) / \(total)：\(trackTitle)"
                    if isNewOrdinal {
                        log("开始处理 [\(current)/\(total)]：\(trackTitle)")
                    } else {
                        log("检测到第 \(current) 首曲目重复拉起（第 \(appleBatchSameTrackRepeats + 1) 次）：\(trackTitle)")
                    }
                    if let existingIdx = appleBatchOrdinalToIndex[current], job.entries.indices.contains(existingIdx) {
                        if !isGenericResourceType { job.entries[existingIdx].title = trackTitle }
                        appleBatchTrackIndex = existingIdx
                    } else if job.entries.count == 1, job.entries[0].url != nil {
                        let entry = DownloadJobEntry(title: trackTitle, artist: "", url: nil, state: .downloading, detail: "第 \(current) / \(total) 首")
                        job.entries[0] = entry
                        appleBatchOrdinalToIndex[current] = 0
                        appleBatchTrackIndex = 0
                    } else {
                        let entry = DownloadJobEntry(title: trackTitle, artist: "", url: nil, state: .downloading, detail: "第 \(current) / \(total) 首")
                        job.entries.append(entry)
                        let newIdx = job.entries.count - 1
                        appleBatchOrdinalToIndex[current] = newIdx
                        appleBatchTrackIndex = newIdx
                    }
                    if appleBatchSameTrackRepeats >= 2, !songLoopFailure {
                        songLoopFailure = true
                        songLoopPhase = loopDetector.phase == .idle ? .downloading : loopDetector.phase
                        let reasonText = appleBatchTrackError ?? "该曲目在下载/封装阶段反复重试，已自动止损终止"
                        if let curIdx = appleBatchTrackIndex, job.entries.indices.contains(curIdx) {
                            job.entries[curIdx].state = .failed
                            job.entries[curIdx].detail = "\(reasonText)（建议检查 Apple 账号地区、登录状态或网络代理）"
                        }
                        log("下载轮回止损（\(trackTitle)）：同一曲目反复重试，已终止进程避免无限轮回。原因：\(reasonText)")
                        runner.terminateCurrentDownload()
                    }
                    job.updatedAt = Date()
                    downloadJob = job
                    skipped = job.entries.filter { $0.state == .skipped }.count
                } else {
                    let trackTitle = isGenericResourceType ? "第 \(current) 首" : tail
                    taskDetail = "正在处理 · \(current) / \(total)：\(trackTitle)"
                }
            }
        } else if awaitingAppleBatchTrackTitle {
            awaitingAppleBatchTrackTitle = false
            if isBatchAppleList,
               let curIdx = appleBatchTrackIndex,
               var job = downloadJob,
               job.entries.indices.contains(curIdx),
               let realTitle = DownloadLoopGuard.extractTrackTitleCandidate(from: line) {
                consumedTrackTitleLine = true
                job.entries[curIdx].title = realTitle
                job.updatedAt = Date()
                downloadJob = job
                let ord = appleBatchCurrentOrdinal ?? (curIdx + 1)
                let total = queue ?? job.entries.count
                taskDetail = "正在处理 · \(ord) / \(total)：\(realTitle)"
                log("识别曲名 [\(ord)/\(total)]：\(realTitle)")
            }
        }
        let lowerLine = line.lowercased()
        let activeTrackName: String = {
            if isBatchAppleList, let curIdx = appleBatchTrackIndex, let job = downloadJob, job.entries.indices.contains(curIdx) {
                return job.entries[curIdx].title
            }
            if let idx = jobCurrentIndex, let job = downloadJob, job.entries.indices.contains(idx) {
                return job.entries[idx].title
            }
            return "当前曲目"
        }()

        if lowerLine.contains("already exists locally") || lowerLine.contains("file already exists") {
            if !isBatchAppleList, jobCurrentIndex != nil {
                currentSongAlreadyExists = true
            } else if isBatchAppleList, let curIdx = appleBatchTrackIndex, var job = downloadJob, job.entries.indices.contains(curIdx) {
                job.entries[curIdx].state = .downloaded
                job.entries[curIdx].detail = "本地已存在，无需重复下载"
                job.updatedAt = Date()
                downloadJob = job
            }
            log("本地已存在，跳过重复下载：\(activeTrackName)")
        } else if !isTrackHeaderLine, !consumedTrackTitleLine, let extracted = DownloadLoopGuard.extractSanitizedError(from: line) {
            var effectiveReason = extracted.reason
            if DownloadLoopGuard.isWrapperSession500Error(extracted.reason) {
                consecutiveWrapperSession500Count += 1
                if consecutiveWrapperSession500Count >= 2 {
                    let reloginGuidance = "登录会话可能已失效（连续出现 \(extracted.reason)），请到「设置 → Apple 账号」先点「退出登录 / 清除登录数据」再重新登录"
                    effectiveReason = reloginGuidance
                    appleLoginNote = reloginGuidance
                }
            }
            let dedupKey = "\(activeTrackName)|\(effectiveReason)"
            if !isBatchAppleList, jobCurrentIndex != nil {
                if extracted.isPermanentSkip {
                    currentSongPermanentSkipReason = effectiveReason
                } else {
                    currentSongErrorDetail = effectiveReason
                }
            }
            if isBatchAppleList, let curIdx = appleBatchTrackIndex, var job = downloadJob, job.entries.indices.contains(curIdx) {
                appleBatchTrackError = effectiveReason
                appleBatchTrackSkipped = extracted.isPermanentSkip
                job.entries[curIdx].state = extracted.isPermanentSkip ? .skipped : .failed
                job.entries[curIdx].detail = effectiveReason
                job.updatedAt = Date()
                downloadJob = job
                skipped = job.entries.filter { $0.state == .skipped }.count
            }
            if lastLoggedErrorKey != dedupKey {
                lastLoggedErrorKey = dedupKey
                log("\(extracted.isPermanentSkip ? "跳过" : "下载异常")（\(activeTrackName)）：\(effectiveReason)")
            }
        }

        // Do not surface raw subprocess output: it may contain account/session values.
        if line.localizedCaseInsensitiveContains("temari library error") {
            downloadIssue = "下载器缺少可用的 Temari 动态库，尚未下载歌曲。"
        }
        if let percentValue {
            percent = percentValue
            let loopThreshold = isBatchAppleList ? 3 : 2
            let looped = jobCurrentIndex != nil && loopDetector.observe(
                percent: percentValue,
                decrypting: decrypting,
                downloading: downloading,
                threshold: loopThreshold
            )
            // Only forward progress (or reaching >= 95%) refreshes the idle watchdog;
            // oscillating or regressing percentages must never keep a stuck run alive.
            if loopDetector.lastObservedAdvanced {
                lastDownloadActivity = Date()
            }
            if looped, !songLoopFailure {
                songLoopFailure = true
                songLoopPhase = loopDetector.phase
                let stageText = (loopDetector.phase == .decrypting || loopDetector.sawDecrypting) ? "封装/解密阶段" : "音频下载阶段"
                let cause = (isBatchAppleList ? appleBatchTrackError : currentSongErrorDetail) ?? "接口拉流或封装反复回退"
                taskDetail = "\(stageText)进度反复回退，已终止当前阻塞任务"
                log("下载轮回止损（\(activeTrackName)）：检测到\(stageText)进度反复回退（\(cause)），已终止进程避免无限重试。下一步：请检查 Apple 账号所属地区、登录状态或网络代理。")
                runner.terminateCurrentDownload()
            }
        } else if decrypting, jobCurrentIndex != nil {
            let looped = loopDetector.observe(percent: loopDetector.peak, decrypting: true, downloading: false, threshold: isBatchAppleList ? 3 : 2)
            if looped, !songLoopFailure {
                songLoopFailure = true
                songLoopPhase = .decrypting
                taskDetail = "封装/解密阶段反复回退，已终止当前阻塞任务"
                log("下载轮回止损（\(activeTrackName)）：封装/解密阶段反复回退，已终止进程避免无限重试。")
                runner.terminateCurrentDownload()
            }
        } else if !downloading {
            lastDownloadActivity = Date()
        }
        if decrypting, !songLoopFailure { taskDetail = "正在封装音频" }
    }

    private func monitorDownloadedFiles() {
        progressMonitor?.cancel()
        let session = generation
        let directory = root
        let previous = snapshot
        let service = importer
        progressMonitor = Task { [weak self] in
            var stable: [URL: FileSignature] = [:]
            var verified: [URL: FileSignature] = [:]
            while !Task.isCancelled {
                let last = stable
                let checked = verified
                let scan = await Task.detached(priority: .utility) {
                    service.downloadProgress(in: directory, comparedTo: previous, lastScan: last, verified: checked)
                }.value
                guard !Task.isCancelled, let self, self.busy, self.generation == session else { return }
                stable = scan.current
                verified = scan.verified
                self.completed = verified.count
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    /// One amdl process now covers exactly one song, so an exit here ends a
    /// song, not the job: record the outcome in the ledger, then either
    /// start the next pending song or, when the queue drains, wrap up.
    private func finished(_ status: Int32) {
        guard busy else { return }
        songWatchdog?.cancel()
        guard downloadJob != nil, jobCurrentIndex != nil else { wrapUpDownload(); return }
        let session = generation
        let service = importer
        let directory = root
        let baseline = jobBaseline
        let timedOut = songTimedOut
        let loopFailure = songLoopFailure
        let isBatchAppleList = pendingPlaylist == nil
        workflow = Task {
            let scan = Task.detached(priority: .utility) { service.changedAudioFiles(in: directory, comparedTo: baseline) }
            let rawChanged = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            guard !Task.isCancelled, session == generation, !shutDown else { return }
            if let downloadIssue { fail("下载未确认完成", downloadIssue); return }
            // Reject zero-duration / empty-header shell files (e.g. 754-byte fMP4 init-only m4a)
            // left behind when amdl fails mid-decryption; move them to Trash immediately.
            // Also sweep orphaned *.tmp-* / *.part download artifacts (e.g. cover.tmp-1269792031)
            // once the downloader subprocess has exited.
            let checked = await Task.detached(priority: .utility) {
                var valid = rawChanged
                valid.removeAll(keepingCapacity: true)
                var corrupt: [URL] = []
                for item in rawChanged {
                    if Self.isValidAudioFile(item.url) {
                        valid.append(item)
                    } else {
                        corrupt.append(item.url)
                    }
                }
                let staleTemps = Self.cleanupStaleTemporaryFiles(in: directory)
                return (valid, corrupt, staleTemps)
            }.value
            guard !Task.isCancelled, session == generation, !shutDown else { return }
            let changed = checked.0
            let corruptFiles = checked.1
            let staleTemps = checked.2
            if !corruptFiles.isEmpty {
                for bad in corruptFiles {
                    try? FileManager.default.trashItem(at: bad, resultingItemURL: nil)
                }
                log("已拦截并清理 \(corruptFiles.count) 个 0 秒/空壳损坏文件（已移至废纸篓）：\(corruptFiles.map(\.lastPathComponent).joined(separator: "、"))")
            }
            if !staleTemps.isEmpty {
                log("已清理 \(staleTemps.count) 个下载残留临时文件：\(staleTemps.map(\.lastPathComponent).joined(separator: "、"))")
            }
            guard var job = downloadJob, let idx = jobCurrentIndex, job.entries.indices.contains(idx) else { wrapUpDownload(); return }
            var retryDelay: Int?
            let loopStageText = songLoopPhase == .decrypting ? "封装/解密阶段" : "音频下载阶段"
            let nextStepHint = "建议检查 Apple 账号所属地区、重新登录本地下载服务或核查网络代理"
            if isBatchAppleList, let lastTrackIdx = appleBatchTrackIndex, job.entries.indices.contains(lastTrackIdx) {
                if job.entries[lastTrackIdx].state == .downloading {
                    if loopFailure {
                        let cause = appleBatchTrackError ?? "\(loopStageText)进度反复回退"
                        job.entries[lastTrackIdx].state = .failed
                        job.entries[lastTrackIdx].detail = "\(cause)，已止损终止（\(nextStepHint)）"
                    } else if let err = appleBatchTrackError {
                        job.entries[lastTrackIdx].state = appleBatchTrackSkipped ? .skipped : .failed
                        job.entries[lastTrackIdx].detail = appleBatchTrackSkipped ? err : "\(err)（\(nextStepHint)）"
                    } else if timedOut {
                        job.entries[lastTrackIdx].state = .timedOut
                        job.entries[lastTrackIdx].detail = "长时间无进展，已跳过（\(nextStepHint)）"
                    } else if !corruptFiles.isEmpty && changed.isEmpty {
                        job.entries[lastTrackIdx].state = .failed
                        job.entries[lastTrackIdx].detail = "音频封装失败（仅生成空壳文件已清理；\(nextStepHint)）"
                    } else if status != 0 && changed.isEmpty {
                        job.entries[lastTrackIdx].state = .failed
                        job.entries[lastTrackIdx].detail = "下载器退出代码 \(status)（\(nextStepHint)）"
                    } else {
                        job.entries[lastTrackIdx].state = .downloaded
                        job.entries[lastTrackIdx].detail = "已处理"
                    }
                }
                let finalTrack = job.entries[lastTrackIdx]
                if finalTrack.state == .failed || finalTrack.state == .timedOut || finalTrack.state == .skipped {
                    log("下载终局[\(finalTrack.state == .skipped ? "跳过" : (finalTrack.state == .timedOut ? "超时" : "失败"))]：\(finalTrack.title)（\(finalTrack.detail ?? "未知原因")）")
                } else {
                    log("下载终局[完成]：\(finalTrack.title)")
                }
                appleBatchTrackIndex = nil
                appleBatchTrackError = nil
                appleBatchTrackSkipped = false
                skipped = job.entries.filter { $0.state == .skipped }.count
                let failedCount = job.entries.filter { $0.state == .failed || $0.state == .timedOut }.count
                if skipped > 0 || failedCount > 0 {
                    log("整单下载结束：新增 \(changed.count) 首，跳过 \(skipped) 首，异常 \(failedCount) 首（详见队列「跳过与异常」）。")
                }
            } else if loopFailure {
                // Terminal on first sight: retrying immediately only loops again.
                let cause = (isBatchAppleList ? appleBatchTrackError : currentSongErrorDetail) ?? "\(loopStageText)进度反复回退"
                job.entries[idx].state = isBatchAppleList && !changed.isEmpty ? .downloaded : .failed
                job.entries[idx].detail = isBatchAppleList
                    ? (changed.isEmpty
                        ? "\(cause)，已止损终止且未重复重来（\(nextStepHint)）"
                        : "本次新增 \(changed.count) 首；部分曲目因\(cause)已终止（未重复重来）")
                    : "\(cause)，已止损终止不再重试（\(nextStepHint)）"
                log(isBatchAppleList
                    ? "下载终局[止损]：\(job.entries[idx].title)（新增 \(changed.count) 首；原因：\(cause)；\(nextStepHint)）"
                    : "下载终局[失败]：\(job.entries[idx].title)（已尝试 \(job.entries[idx].attempts) 次；原因：\(cause)；\(nextStepHint)）")
            } else if isBatchAppleList && !changed.isEmpty {
                // Whole Apple playlist/album produced new tracks: never restart the entire
                // playlist from track 1 even if some tracks returned non-zero or timed out.
                job.entries[idx].state = .downloaded
                job.entries[idx].detail = status == 0 && !timedOut
                    ? "新增 \(changed.count) 首"
                    : "新增 \(changed.count) 首；部分曲目未能下载（已跳过，未重头循环）"
                if status != 0 || timedOut {
                    log("整单下载结束：本次新增 \(changed.count) 首；部分曲目因区域/版权或超时未能下载。")
                } else {
                    log("下载终局[完成]：\(job.entries[idx].title)（新增 \(changed.count) 首）")
                }
            } else if !isBatchAppleList, currentSongAlreadyExists {
                consecutiveHardFailures = 0
                job.entries[idx].state = .downloaded
                job.entries[idx].detail = "本地已存在，无需重复下载"
                log("下载终局[已存在]：\(job.entries[idx].title)")
            } else if !isBatchAppleList, let skipReason = currentSongPermanentSkipReason {
                // Never retry songs that Apple Music explicitly reports as unavailable in this region/account.
                job.entries[idx].state = .skipped
                job.entries[idx].detail = skipReason
                skipped = job.entries.filter { $0.state == .skipped }.count
                log("下载终局[跳过]：\(job.entries[idx].title)（\(skipReason)）")
            } else if timedOut || status != 0 || changed.isEmpty {
                let fallbackReason = !corruptFiles.isEmpty
                    ? "音频封装失败（仅生成空壳文件已清理）"
                    : (timedOut ? "长时间无进展"
                        : (status != 0 ? "下载器退出代码 \(status)" : "未发现新落盘的音频文件"))
                let reason = currentSongErrorDetail ?? fallbackReason
                let attempts = job.entries[idx].attempts
                // At most 1 quick retry (2 attempts total) so unrecoverable account/network errors
                // never spawn hundreds of retry tasks across a large playlist.
                if !isBatchAppleList, attempts < 2, consecutiveHardFailures < 3 {
                    let backoff = 4
                    job.entries[idx].state = .pending
                    job.entries[idx].detail = "\(reason)；\(backoff) 秒后第 \(attempts + 1)/2 次重试"
                    log("准备重试（第 \(attempts + 1)/2 次）：\(job.entries[idx].title)（原因：\(reason)），\(backoff) 秒后重试。")
                    retryDelay = backoff
                } else {
                    consecutiveHardFailures += 1
                    job.entries[idx].state = timedOut ? .timedOut : .failed
                    job.entries[idx].detail = "\(reason)；已停止重试（\(nextStepHint)）"
                    log("下载终局[\(timedOut ? "超时" : "失败")]：\(job.entries[idx].title)（已尝试 \(attempts) 次，原因：\(reason)；\(nextStepHint)）")
                }
            } else {
                consecutiveHardFailures = 0
                consecutiveWrapperSession500Count = 0
                let savedNames = changed.map { $0.url.lastPathComponent }.joined(separator: "、")
                job.entries[idx].state = .downloaded
                job.entries[idx].detail = savedNames
                log("下载终局[完成]：\(job.entries[idx].title) → \(savedNames)")
            }
            job.updatedAt = Date()
            downloadJob = job
            persistJob()
            jobCurrentIndex = nil
            // Circuit breaker: if 6 consecutive songs hard-fail with 0 files downloaded,
            // stop spawning dozens more failing subprocesses and surface an actionable error immediately.
            if !isBatchAppleList, consecutiveHardFailures >= 6,
               job.entries.contains(where: { $0.state == .pending }) {
                fail("连续多首下载未成功，已暂停队列", "请检查 Apple 账号登录状态、账号所属地区或代理网络配置，修复后点「继续下载」即可接着跑。")
                return
            }
            if let retryDelay {
                phase = "等待重试"
                taskDetail = "\(retryDelay) 秒后重试：\(job.entries[idx].title)"
                do { try await Task.sleep(for: .seconds(retryDelay)) } catch { return }
                guard !Task.isCancelled, session == generation, !shutDown, busy else { return }
            }
            startNextJobSong(session: session)
        }
    }

    private func startNextJobSong(session: UUID) {
        guard session == generation, busy else { return }
        guard var job = downloadJob,
              let idx = job.entries.firstIndex(where: { $0.state == .pending }),
              let url = job.entries[idx].url else { wrapUpDownload(); return }
        job.entries[idx].state = .downloading
        job.entries[idx].attempts += 1
        job.updatedAt = Date()
        downloadJob = job
        persistJob()
        jobCurrentIndex = idx
        appleBatchTrackIndex = nil
        appleBatchCurrentOrdinal = nil
        appleBatchOrdinalToIndex = [:]
        appleBatchSameTrackRepeats = 0
        appleBatchTrackError = nil
        appleBatchTrackSkipped = false
        awaitingAppleBatchTrackTitle = false
        currentSongPermanentSkipReason = nil
        currentSongErrorDetail = nil
        lastLoggedErrorKey = nil
        currentSongAlreadyExists = false
        songTimedOut = false
        songLoopFailure = false
        songLoopPhase = .idle
        loopDetector = DownloadLoopGuard.ProgressLoopDetector()
        percent = 0
        lastDownloadActivity = Date()
        // Account storefront from wrapper-lite /status always wins (it reflects the actual signed-in Apple ID's license region);
        // only fall back to the URL's storefront when the account storefront is not yet known.
        if let targetRegion = accountStorefront ?? DownloadLoopGuard.storefront(from: url) {
            let configURL = root.appendingPathComponent("config.yaml")
            if let config = try? String(contentsOf: configURL, encoding: .utf8),
               let configRegion = DownloadLoopGuard.configStorefront(from: config),
               targetRegion != configRegion {
                let updated = DownloadConfiguration.settingStorefront(targetRegion, in: config)
                try? updated.write(to: configURL, atomically: true, encoding: .utf8)
                log("地区自适应：已将下载配置由 \(configRegion) 区对齐至 \(targetRegion) 区。")
            }
        }
        let total = job.entries.filter { $0.url != nil }.count
        let done = job.entries.filter { $0.state == .downloaded }.count
        phase = "正在下载"
        taskTitle = job.name
        let entry = job.entries[idx]
        let trackLabel = entry.title + (entry.artist.isEmpty ? "" : " · \(entry.artist)")
        taskDetail = "正在下载 · \(done + 1) / \(total)：\(trackLabel)"
        log("开始下载 [\(done + 1)/\(max(1, total))]（第 \(entry.attempts) 次尝试）：\(trackLabel)")
        let service = importer
        let directory = root
        workflow = Task {
            let scan = Task.detached(priority: .utility) { service.snapshotAudioFiles(in: directory) }
            let files = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            guard session == generation, busy, !Task.isCancelled else { return }
            jobBaseline = files
            let proxy = configuredProxy()
            runner.start(binaryPath: componentsRoot.appendingPathComponent("amdl").path,
                         workingDirectory: root.path, urls: [url],
                         wrapperLauncherPath: wrapperDir.appendingPathComponent("start-local.sh").path,
                         wrapperURL: URL(string: "http://127.0.0.1:12340")!, quality: quality,
                         batchFolder: pendingPlaylist?.name,
                         wrapperProxy: proxy) { [weak self] result in
                guard let self, self.generation == session else { return }
                if case .failure(let error) = result { self.fail("下载服务未就绪", error.localizedDescription) }
            }
            startSongWatchdog(session: session)
        }
    }

    /// A song that produces no downloader output for 150 seconds (or runs
    /// past 15 minutes in total) is treated as stalled: amdl is terminated
    /// for that song only, the ledger marks it timed out, and the queue
    /// moves on instead of freezing the whole playlist like before.
    private func startSongWatchdog(session: UUID) {
        songWatchdog?.cancel()
        let started = Date()
        songWatchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.generation == session, self.busy, self.jobCurrentIndex != nil else { return }
                let idle = Date().timeIntervalSince(self.lastDownloadActivity)
                // The total-runtime cap applies to single-song jobs only: an
                // Apple playlist arrives as one process for the whole list
                // and may legitimately run longer.
                let totalCapExceeded = self.pendingPlaylist != nil && Date().timeIntervalSince(started) > 900
                if idle > 150 || totalCapExceeded {
                    self.songTimedOut = true
                    self.log("单曲下载长时间无进展，已跳过并继续下一首。")
                    self.runner.terminateCurrentDownload()
                    return
                }
            }
        }
    }

    private func persistJob() {
        guard let job = downloadJob else { return }
        do { try DownloadJobStore(root: root).save(job) }
        catch { log("任务记录未保存：\(error.localizedDescription)") }
    }

    private func refreshReviewable() {
        guard let job = downloadJob else { reviewableSkips = []; return }
        reviewableSkips = job.entries.enumerated().compactMap { index, entry in
            guard entry.state == .skipped, let review = entry.review else { return nil }
            return ReviewableSkip(id: "\(job.id)#\(index)", jobID: job.id, entryIndex: index,
                                  title: entry.title, artist: entry.artist,
                                  candidateTitle: review.title, candidateArtist: review.artist,
                                  candidateAlbum: review.album, reason: review.reason, score: review.score)
        }
    }

    /// Download one song the matcher would not accept automatically, using
    /// the reviewed candidate the user picked from the review list. The
    /// entry flips back to pending with the candidate's URL and the usual
    /// per-song queue takes it from there; wrap-up renumbers it into the
    /// playlist folder and rebuilds the report with the new state.
    func downloadReview(_ skip: ReviewableSkip) {
        guard !busy, !importing, !loadingLocalState, !shutDown else { return }
        let loaded = (downloadJob?.id == skip.jobID) ? downloadJob : DownloadJobStore(root: root).load(id: skip.jobID)
        guard var job = loaded,
              job.entries.indices.contains(skip.entryIndex),
              let review = job.entries[skip.entryIndex].review else { return }
        job.entries[skip.entryIndex].url = review.url
        job.entries[skip.entryIndex].state = .pending
        job.entries[skip.entryIndex].review = nil
        job.entries[skip.entryIndex].detail = "人工复核确认下载"
        job.finishedAt = nil
        job.updatedAt = Date()
        downloadJob = job
        persistJob()
        refreshReviewable()
        if let selected = selectedPlaylist, selected.id == job.id { pendingPlaylist = selected }
        downloadIssue = nil
        busy = true; failed = false; percent = 0; completed = 0; queue = 1
        skipped = job.entries.filter { $0.state == .skipped }.count
        generation = UUID()
        let session = generation
        phase = "正在准备"; taskTitle = "正在下载复核歌曲"
        taskDetail = "\(skip.title)" + (skip.artist.isEmpty ? "" : " · \(skip.artist)")
        log("按复核确认下载：《\(review.title)》· \(review.artist)")
        workflow = Task { [self] in
            do {
                try applyDownloadSettings()
                let service = importer
                let directory = root
                let scan = Task.detached(priority: .utility) { service.snapshotAudioFiles(in: directory) }
                let files = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
                try Task.checkCancellation()
                guard session == generation else { return }
                snapshot = files
                startNextJobSong(session: session)
            } catch {
                guard !Task.isCancelled, session == generation else { return }
                fail("下载没有完成", error.localizedDescription)
            }
        }
    }

    /// NetEase-first runs: fetch every entry that carries a NetEase ID
    /// straight from NetEase before the Apple queue starts. Successes flip
    /// to downloaded with the source tagged, so the per-song queue skips
    /// them and wrap-up reconciliation treats the files like any other
    /// download. Failures keep their Apple route; the reason is remembered
    /// so wrap-up can annotate the ledger (e.g. 需要黑胶 VIP) instead of
    /// retrying a download that cannot succeed.
    private func prefetchNetease(session: UUID, selection: PlaylistSelection) async {
        guard var job = downloadJob,
              let folderName = DownloaderRunner.sanitizedBatchFolder(selection.name) else { return }
        let targets = job.entries.indices.filter { job.entries[$0].neteaseID != nil }
        guard !targets.isEmpty else { return }
        let folder = root.appendingPathComponent("AM-DL downloads").appendingPathComponent(folderName)
        let client = FallbackSourceClient(cookieHeader: neteaseCookieHeader)
        phase = "正在从网易云直下"
        var fetchedCount = 0
        for (offset, index) in targets.enumerated() {
            guard session == generation, !Task.isCancelled, !shutDown else { return }
            guard let neteaseID = job.entries[index].neteaseID else { continue }
            taskDetail = "网易云直下 · \(offset + 1) / \(targets.count)：\(job.entries[index].title)"
            do {
                let fetched = try await client.fetch(neteaseID: neteaseID, title: job.entries[index].title, artist: job.entries[index].artist, into: folder)
                job.entries[index].state = .downloaded
                job.entries[index].source = "netease"
                job.entries[index].detail = fetched.format == "flac" ? "网易云直下 · 无损 FLAC" : "网易云直下" + (fetched.bitrateKbps.map { " · 约 \($0) kbps" } ?? "")
                fetchedCount += 1
            } catch {
                neteasePrefetchNotes[neteaseID] = await client.unavailabilityNote(neteaseID: neteaseID)
            }
        }
        job.updatedAt = Date()
        downloadJob = job
        persistJob()
        skipped = job.entries.filter { $0.state == .skipped }.count
        refreshReviewable()
        log("网易云优先：直下成功 \(fetchedCount) / \(targets.count) 首，其余走 Apple 匹配补缺。")
    }

    /// Runs once when the per-song queue drains: save the selection, verify
    /// local matches, renumber, then close out the job ledger with its
    /// end-of-run report.
    private func wrapUpDownload() {
        guard busy else { return }
        progressMonitor?.cancel()
        songWatchdog?.cancel()
        let session = generation
        let service = importer
        let directory = root
        let previous = snapshot
        phase = "正在核对文件"
        workflow = Task {
            // Fallback pass: songs the Apple matcher skipped get one attempt
            // straight from NetEase by their exact track ID before the file
            // reconciliation below, so anything fetched lands in the same
            // batch folder and flows through numbering and health checks
            // like a normal download. The ledger tags the source.
            if fallbackEnabled, var job = downloadJob, let selection = pendingPlaylist,
               let folderName = DownloaderRunner.sanitizedBatchFolder(selection.name) {
                let skippedIndices = job.entries.indices.filter { job.entries[$0].state == .skipped && job.entries[$0].neteaseID != nil }
                if !skippedIndices.isEmpty {
                    phase = "正在尝试备用源"
                    let folder = directory.appendingPathComponent("AM-DL downloads").appendingPathComponent(folderName)
                    let client = FallbackSourceClient(cookieHeader: self.neteaseCookieHeader)
                    var fetchedCount = 0
                    var annotatedCount = 0
                    for index in skippedIndices {
                        guard !Task.isCancelled, session == generation, !shutDown else { return }
                        let entry = job.entries[index]
                        guard let neteaseID = entry.neteaseID else { continue }
                        // A NetEase-first run already learned why this track
                        // cannot be fetched; record that in the ledger
                        // instead of asking again.
                        if let note = neteasePrefetchNotes[neteaseID] {
                            job.entries[index].detail = note
                            annotatedCount += 1
                            continue
                        }
                        do {
                            let fetched = try await client.fetch(neteaseID: neteaseID, title: entry.title, artist: entry.artist, into: folder)
                            job.entries[index].state = .downloaded
                            job.entries[index].source = "netease"
                            job.entries[index].detail = fetched.format == "flac" ? "网易云直下 · 无损 FLAC" : "网易云直下" + (fetched.bitrateKbps.map { " · 约 \($0) kbps" } ?? "")
                            if pendingPlaylist?.tracks.contains(where: { $0.title == entry.title && $0.artist == entry.artist }) == false {
                                pendingPlaylist?.tracks.append(PlaylistSong(title: entry.title, artist: entry.artist, album: entry.album, neteaseID: neteaseID))
                            }
                            fetchedCount += 1
                            log("备用源补下：《\(entry.title)》· \(entry.artist)（网易云直下，来源已记录）")
                        } catch {
                            // The ledger, not just the log, must say why the
                            // song is missing — above all when the honest
                            // answer is "needs 黑胶 VIP".
                            if let fallbackError = error as? FallbackSourceClient.FallbackError {
                                switch fallbackError {
                                case .noStream:
                                    job.entries[index].detail = await client.unavailabilityNote(neteaseID: neteaseID)
                                case .emptyDownload:
                                    job.entries[index].detail = "网易云返回的文件不完整"
                                }
                            } else {
                                job.entries[index].detail = "网易云下载失败：\(error.localizedDescription)"
                            }
                            annotatedCount += 1
                            log("备用源未下到：《\(entry.title)》· \(entry.artist)：\(error.localizedDescription)")
                        }
                    }
                    if fetchedCount > 0 || annotatedCount > 0 {
                        job.updatedAt = Date()
                        downloadJob = job
                        persistJob()
                        refreshReviewable()
                    }
                    phase = "正在核对文件"
                }
            }
            let scan = Task.detached(priority: .utility) {
                let files = service.changedAudioFiles(in: directory, comparedTo: previous)
                let cleaned = Self.cleanupStaleTemporaryFiles(in: directory)
                return (files, cleaned)
            }
            let scanResult = await withTaskCancellationHandler(operation: { await scan.value }, onCancel: { scan.cancel() })
            let changed = scanResult.0
            let wrapCleaned = scanResult.1
            guard !Task.isCancelled, session == generation, !shutDown else { return }
            if !wrapCleaned.isEmpty {
                log("收尾清理了 \(wrapCleaned.count) 个下载残留临时文件：\(wrapCleaned.map(\.lastPathComponent).joined(separator: "、"))")
            }
            snapshot.removeAll()
            do {
                if let playlist = pendingPlaylist {
                    try PlaylistLibrary(root: root).save(playlist)
                    selectedPlaylist = playlist
                } else {
                    try PlaylistLibrary(root: root).clearSelection()
                    selectedPlaylist = nil
                }
            } catch {
                fail("歌单记录未保存", "音频已保留，请重试以保存歌单归属后再导入。")
                return
            }
            var missing = 0
            var localCount: Int?
            if let selection = pendingPlaylist {
                do {
                    let checked = try await Task.detached(priority: .utility) {
                        try PlaylistLibrary(root: directory).nativeFiles(for: selection)
                    }.value
                    guard !Task.isCancelled, session == generation, !shutDown else { return }
                    missing = checked.missing
                    localCount = checked.files.count
                } catch {
                    let specific = downloadJob?.entries.compactMap(\.detail).first(where: { !$0.isEmpty })
                    fail("下载未确认完成", downloadIssue ?? specific ?? "无法确认专辑或歌单中的本地歌曲；已有文件均保留。")
                    return
                }
            } else {
                let jobDone = downloadJob?.entries.filter { $0.state == .downloaded }.count ?? 0
                let jobAttention = downloadJob?.entries.filter { $0.state == .skipped || $0.state == .failed || $0.state == .timedOut }.count ?? 0
                missing = jobAttention
                if jobDone > 0 { localCount = jobDone }
                if changed.isEmpty && jobDone == 0 {
                    let specificEntry = downloadJob?.entries.first(where: { $0.state == .failed || $0.state == .timedOut || $0.state == .skipped })
                    let specificDetail: String? = specificEntry.map { entry in
                        let why = (entry.detail?.isEmpty == false) ? entry.detail! : "下载失败"
                        return "《\(entry.title)》：\(why)"
                    }
                    let reason = specificDetail
                        ?? (jobAttention > 0
                            ? "共 \(jobAttention) 首跳过或异常（可在队列「跳过与异常」查看具体曲目与原因）。"
                            : "未发现新增或更新的音频；可能已存在，也可能下载器未成功，请检查下载目录和服务。")
                    fail("下载未确认完成", downloadIssue ?? reason)
                    return
                }
            }
            if let downloadIssue {
                fail("下载未确认完成", downloadIssue)
                return
            }
            if let selection = pendingPlaylist {
                let renumbered = await Task.detached(priority: .utility) {
                    PlaylistLibrary(root: directory).renumberBatchFolder(for: selection)
                }.value
                guard !Task.isCancelled, session == generation, !shutDown else { return }
                if renumbered.renamed > 0 {
                    log("已按歌单顺序整理下载编号：\(renumbered.renamed) 首。")
                }
                let playlistCount = await Task.detached(priority: .utility) {
                    PlaylistLibrary(root: directory).writeM3U(for: selection)
                }.value
                guard !Task.isCancelled, session == generation, !shutDown else { return }
                if playlistCount > 0 {
                    log("已生成通用播放列表（.m3u8）：\(playlistCount) 首，其他播放器打开歌单文件夹即可使用。")
                }
            }
            phase = "正在核对文件"
            let rateCap = quality.maximumSampleRate
            let healthWarnings = await Task.detached(priority: .utility) { () -> [String] in
                var warnings: [String] = []
                let checker = IPodImporter()
                for item in changed {
                    let result = checker.healthCheck(item.url)
                    if !result.playable {
                        warnings.append("文件不可播：\(item.url.lastPathComponent)")
                    } else if let rate = result.sampleRate, rate > rateCap {
                        warnings.append("采样率 \(rate) Hz 超过当前音质上限：\(item.url.lastPathComponent)")
                    }
                }
                return warnings
            }.value
            guard !Task.isCancelled, session == generation, !shutDown else { return }
            for warning in healthWarnings { log("体检：\(warning)") }
            busy = false
            completed = changed.count; percent = 100
            phase = missing > 0 ? "下载结束 · 含跳过或异常" : "下载完成"
            taskTitle = "新增或更新 \(changed.count) 首" + (localCount.map { " · 本地就绪 \($0) 首" } ?? "")
            taskDetail = missing > 0 ? "另有 \(missing) 首跳过或未下载（可在队列「跳过与异常」查看明细）" : "本地检查完成；不会自动导入设备"
            log("下载器结束；新增或更新 \(changed.count) 个音频文件，\(missing) 首未匹配或未下载。")
            if var job = downloadJob {
                job.finishedAt = Date()
                job.updatedAt = Date()
                let names = { (state: DownloadJobEntryState) -> [String] in
                    job.entries.filter { $0.state == state }.map { $0.artist.isEmpty ? $0.title : "\($0.title) · \($0.artist)" }
                }
                let fallbackNames = job.entries.filter { $0.state == .downloaded && $0.source == "netease" }
                    .map { $0.artist.isEmpty ? $0.title : "\($0.title) · \($0.artist)" }
                let report = DownloadJobReport(generatedAt: Date(), downloaded: names(.downloaded),
                                               skipped: names(.skipped), failed: names(.failed), timedOut: names(.timedOut),
                                               warnings: healthWarnings, fallbackDownloads: fallbackNames)
                job.report = report
                downloadJob = job
                persistJob()
                refreshReviewable()
                let skippedLines = job.entries.filter { $0.state == .skipped }.map { entry -> String in
                    let base = entry.artist.isEmpty ? entry.title : "\(entry.title) · \(entry.artist)"
                    if let review = entry.review { return base + "（最接近候选：《\(review.title)》· \(review.artist)，\(review.reason)）" }
                    return base
                }
                if !skippedLines.isEmpty { log("跳过 \(skippedLines.count) 首：\(skippedLines.joined(separator: "；"))") }
                if !report.failed.isEmpty { log("失败 \(report.failed.count) 首：\(report.failed.joined(separator: "；"))") }
                if !report.timedOut.isEmpty { log("超时跳过 \(report.timedOut.count) 首：\(report.timedOut.joined(separator: "；"))") }
                if !report.fallbackDownloads.isEmpty { log("其中备用源（网易云）补下 \(report.fallbackDownloads.count) 首：\(report.fallbackDownloads.joined(separator: "；"))") }
            }
            refreshDevice()
        }
    }

    /// Export the current playlist's local files to a folder the user
    /// picks, with an .m3u8 beside them: the one general-purpose preset,
    /// original files copied as-is under the playlist's name.
    func exportCurrentPlaylist() {
        guard !busy, !importing, !loadingLocalState, !shutDown else { return }
        guard let selection = selectedPlaylist else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "导出到这里"
        panel.message = "把《\(selection.name)》的本地歌曲导出到所选文件夹"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let directory = root
        Task {
            let result = await Task.detached(priority: .utility) { () -> String in
                do {
                    let library = PlaylistLibrary(root: directory)
                    let found = try library.nativeFiles(for: selection)
                    let folderName = PlaylistLibrary.deviceFolderName(selection)
                    let folder = destination.appendingPathComponent(folderName)
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    var copied: [URL] = []
                    for item in found.files {
                        let target = folder.appendingPathComponent(item.url.lastPathComponent)
                        if !FileManager.default.fileExists(atPath: target.path) {
                            try FileManager.default.copyItem(at: item.url, to: target)
                        }
                        copied.append(target)
                    }
                    let ordered = PlaylistLibrary.orderedAudioFiles(copied)
                    let content = PlaylistLibrary.m3uContent(name: selection.name, files: ordered, tracks: selection.tracks)
                    try content.write(to: folder.appendingPathComponent(folderName + ".m3u8"), atomically: true, encoding: .utf8)
                    return "已导出 \(ordered.count) 首到 \(folder.path)，含 .m3u8 播放列表。"
                } catch {
                    return "导出失败：\(error.localizedDescription)"
                }
            }.value
            guard !shutDown else { return }
            log(result)
        }
    }

    /// Stage 5c: decode .ncm files the user already downloaded with
    /// the official NetEase client. Decoding is purely local; results
    /// land in the "NCM 导入" folder, and in Rockbox mode they go
    /// straight into the standard import preview from there.
    func importNCM() {
        guard !busy, !importing, !loadingLocalState, !shutDown else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "解码"
        panel.message = "选择官方客户端下载的 .ncm 文件或所在文件夹"
        guard panel.runModal() == .OK else { return }
        importNCM(urls: panel.urls)
    }

    func importNCM(urls: [URL]) {
        guard !busy, !importing, !loadingLocalState, !shutDown else { return }
        var sources: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue {
                if let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil) {
                    for case let file as URL in walker where file.pathExtension.lowercased() == "ncm" {
                        sources.append(file)
                    }
                }
            } else if url.pathExtension.lowercased() == "ncm" {
                sources.append(url)
            }
        }
        guard !sources.isEmpty else {
            fail("没有找到 .ncm 文件", "所选位置里没有扩展名为 .ncm 的文件。")
            return
        }
        busy = true
        phase = "解码 .ncm"
        taskTitle = "正在解码 \(sources.count) 个 .ncm 文件"
        taskDetail = "本地解码，不联网、不需要账号"
        let directory = root
        let session = generation
        workflow = Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> (folder: URL, ok: [String], failed: [String]) in
                let folder = directory.appendingPathComponent("NCM 导入")
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var ok: [String] = []
                var failed: [String] = []
                var usedNames = Set<String>()
                for source in sources {
                    do {
                        let song = try NcmDecoder.decode([UInt8](try Data(contentsOf: source)))
                        let stem = Self.ncmFileStem(song: song, fallback: source.deletingPathExtension().lastPathComponent)
                        var candidate = stem
                        var suffix = 2
                        while usedNames.contains(candidate.lowercased())
                                || FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate + "." + song.format).path) {
                            candidate = "\(stem) (\(suffix))"
                            suffix += 1
                        }
                        usedNames.insert(candidate.lowercased())
                        let fileURL = folder.appendingPathComponent(candidate + "." + song.format)
                        try NcmTagWriter.tagged(song).write(to: fileURL)
                        if let cover = song.cover, !cover.isEmpty {
                            let coverURL = folder.appendingPathComponent(candidate + (song.coverMIME == "image/png" ? ".png" : ".jpg"))
                            try? cover.write(to: coverURL)
                        }
                        ok.append(candidate)
                    } catch {
                        failed.append("\(source.lastPathComponent)：\(error.localizedDescription)")
                    }
                }
                return (folder, ok, failed)
            }.value
            guard !shutDown, generation == session else { return }
            busy = false
            for line in outcome.failed { log("ncm 解码失败 · \(line)") }
            guard !outcome.ok.isEmpty else {
                fail("解码未成功", "没有文件被解开，具体原因已记入运行日志。")
                return
            }
            phase = "解码完成"
            taskTitle = "已解码 \(outcome.ok.count) 首到「NCM 导入」"
            taskDetail = outcome.failed.isEmpty ? "文件在项目目录的「NCM 导入」文件夹中" : "另有 \(outcome.failed.count) 首失败，见运行日志"
            log("ncm 解码完成：\(outcome.ok.count) 首 → \(outcome.folder.path)")
            if resolvedImportMode == .rockbox, device != nil {
                previewDecodedFolder(outcome.folder)
            }
        }
    }

    private nonisolated static func ncmFileStem(song: NcmDecoder.Song, fallback: String) -> String {
        let base: String
        if !song.title.isEmpty {
            base = song.artist.isEmpty ? song.title : "\(song.artist) - \(song.title)"
        } else {
            base = fallback
        }
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = base.components(separatedBy: invalid).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "未命名" : cleaned
    }

    /// The Rockbox half of importMusic(), pointed at an arbitrary
    /// folder instead of the download root: validate, preview, and let
    /// the shared confirm step do the writing.
    private func previewDecodedFolder(_ folder: URL) {
        refreshDevice()
        guard let target = device, target.canImport else { return }
        importing = true; failed = false; percent = 0; queue = nil; completed = 0; skipped = 0
        phase = "1/4 · 扫描歌曲"; taskTitle = "正在统计解码歌曲"
        taskDetail = "先检查歌曲与目标，预览后再开始导入"
        let session = generation
        workflow = Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let service = IPodImporter()
                    try service.validateFilesystem(on: target)
                    return try service.preview(service.audioFiles(in: folder), device: target,
                                               playlistName: "NCM 导入", playlistID: nil, missing: 0)
                }.value
                guard !shutDown, generation == session else { return }
                importing = false
                phase = "等待确认"; taskTitle = "Rockbox 导入预览已就绪"
                taskDetail = "确认后才写入设备"
                rockboxPreview = result
                NotificationCenter.default.post(name: .mbGoImport, object: nil)
            } catch {
                guard !shutDown, generation == session else { return }
                importing = false
                if IPodImporter.isDeviceIOError(error) { deviceIOFailure = true }
                fail("导入预览未完成", error.localizedDescription)
            }
        }
    }

    func chooseImportFolder() {
        guard !busy, !importing, !loadingLocalState, !shutDown else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择文件夹"
        panel.message = "选择包含音乐文件的本地文件夹，导入时会保留原有曲库并自动去重"
        let downloadsDir = root.appendingPathComponent("AM-DL downloads", isDirectory: true)
        panel.directoryURL = FileManager.default.fileExists(atPath: downloadsDir.path) ? downloadsDir : root
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        selectImportFolder(folder)
    }

    func selectImportFolder(_ url: URL) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return }
        selectedFolderURL = url
        coverFlowAlbumName = url.lastPathComponent
        coverFlowCustomCoverURL = nil
        coverFlowPreviewImage = nil
        selectedFolderTrackCount = 0
        selectedFolderBytes = 0
        selectedFolderPreflight = nil
        selectedFolderPreflighting = true
        let targetURL = url
        let activeProfile = device?.identity.importProfile ?? IPodKnowledge.defaultImportProfile
        Task.detached(priority: .utility) {
            let scanned = Self.scanAudioFiles(in: targetURL)
            let totalBytes = scanned.reduce(Int64(0)) { sum, item in
                let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return sum + Int64(size)
            }
            let previewData = Self.extractDefaultCoverData(in: targetURL, tracks: scanned)
            await MainActor.run { [weak self] in
                guard let self, self.selectedFolderURL == targetURL else { return }
                self.selectedFolderTrackCount = scanned.count
                self.selectedFolderBytes = totalBytes
                if self.coverFlowCustomCoverURL == nil, let data = previewData {
                    self.coverFlowPreviewImage = NSImage(data: data)
                }
            }
            let preflight = Self.preflightFolderFormats(scanned, profile: activeProfile)
            await MainActor.run { [weak self] in
                guard let self, self.selectedFolderURL == targetURL else { return }
                self.selectedFolderPreflight = preflight
                self.selectedFolderPreflighting = false
            }
        }
    }

    nonisolated static func preflightFolderFormats(_ files: [URL], profile: IPodProfile) -> FolderFormatPreflight? {
        guard !files.isEmpty else { return nil }
        var direct = 0, sameSpec = 0, highRes = 0, unsupported = 0
        var samples: [String] = []
        let maxRate = profile.losslessSpecifications.map(\.rate).max() ?? 44100
        let targetSummary = maxRate >= 48000 ? "ALAC 16bit / 44.1–48kHz" : "ALAC 16bit / 44.1kHz"
        for url in files {
            let ext = url.pathExtension.lowercased()
            let spec: NativeAudioSpec? = (try? NativeAudioTools.nativeProbe(url)) ?? (try? NativeAudioTools.probe(url))
            guard let spec else {
                unsupported += 1
                if samples.count < 3 { samples.append("\(url.lastPathComponent)（无法读取音频规格）") }
                continue
            }
            let (disposition, reason, _) = NativeAudioPlanner.decision(spec: spec, extension: ext, profile: profile)
            switch disposition {
            case .direct: direct += 1
            case .sameSpecALAC: sameSpec += 1
            case .deferred: highRes += 1
            case .unresolved:
                unsupported += 1
                if samples.count < 3 { samples.append("\(url.lastPathComponent)（\(reason)）") }
            }
        }
        return FolderFormatPreflight(
            directCount: direct,
            sameSpecConvertCount: sameSpec,
            highResDeferredCount: highRes,
            unsupportedCount: unsupported,
            unsupportedSamples: samples,
            targetSummary: targetSummary
        )
    }

    func chooseCoverFlowCover() {
        guard !busy, !importing else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.jpeg, .png, .heic, .tiff, .webP]
        panel.prompt = "选用封面"
        panel.message = "选择作为 Cover Flow 专辑封面的图片（不会修改电脑原音频文件）"
        guard panel.runModal() == .OK, let imageURL = panel.url else { return }
        coverFlowCustomCoverURL = imageURL
        coverFlowPreviewImage = NSImage(contentsOf: imageURL)
    }

    func resetCoverFlowCover() {
        coverFlowCustomCoverURL = nil
        coverFlowPreviewImage = nil
        guard let targetURL = selectedFolderURL else { return }
        Task.detached(priority: .utility) {
            let scanned = Self.scanAudioFiles(in: targetURL)
            let previewData = Self.extractDefaultCoverData(in: targetURL, tracks: scanned)
            await MainActor.run { [weak self] in
                guard let self, self.selectedFolderURL == targetURL, self.coverFlowCustomCoverURL == nil else { return }
                self.coverFlowPreviewImage = previewData.flatMap(NSImage.init(data:))
            }
        }
    }

    func clearImportFolder() {
        selectedFolderURL = nil
        coverFlowAlbumName = ""
        coverFlowCustomCoverURL = nil
        coverFlowPreviewImage = nil
        selectedFolderTrackCount = 0
        selectedFolderBytes = 0
        selectedFolderPreflight = nil
        selectedFolderPreflighting = false
    }

    /// Rejects empty / init-only fMP4 shell files (e.g. 754-byte 0-second m4a)
    /// while staying fast and dependency-free via AVURLAsset.
    nonisolated static func isValidAudioFile(_ url: URL) -> Bool {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size >= 32 * 1024 else { return false }
        let asset = AVURLAsset(url: url)
        let seconds = CMTimeGetSeconds(asset.duration)
        if seconds.isFinite && seconds > 0.5 { return true }
        // FLAC on some macOS builds may report indefinite duration in AVURLAsset;
        // accept non-tiny FLAC files >= 128 KB as valid.
        if url.pathExtension.lowercased() == "flac" && size >= 128 * 1024 { return true }
        return false
    }

    nonisolated private static func extractDefaultCoverData(in folder: URL, tracks: [URL]) -> Data? {
        let fm = FileManager.default
        let coverCandidates = ["cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "folder.png"]
        if let fileCover = coverCandidates
            .map({ folder.appendingPathComponent($0) })
            .first(where: { fm.fileExists(atPath: $0.path) }),
           let data = try? Data(contentsOf: fileCover) {
            return data
        }
        if let firstTrack = tracks.first {
            let asset = AVURLAsset(url: firstTrack)
            for item in asset.commonMetadata where item.commonKey == .commonKeyArtwork {
                if let data = item.dataValue, !data.isEmpty { return data }
            }
        }
        return nil
    }

    nonisolated private static func scanAudioFiles(in folder: URL) -> [URL] {
        let exts: Set<String> = ["m4a", "flac", "mp3", "alac", "aac", "wav", "aiff", "aif"]
        guard let enumerator = FileManager.default.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            if name.hasPrefix("._") { continue }
            guard exts.contains(url.pathExtension.lowercased()) else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true, (values?.fileSize ?? 0) >= 32 * 1024 else { continue }
            result.append(url)
        }
        return result.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    nonisolated private static func stageCoverFlowAlbumCopies(
        urls: [URL],
        folder: URL,
        albumName: String,
        customCoverURL: URL?,
        workRoot: URL,
        progress: (@Sendable (Int, Int, String) -> Void)? = nil
    ) throws -> [(url: URL, root: URL)] {
        let fm = FileManager.default
        let safeFolder = albumName.components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "_")
        let stageRoot = workRoot.appendingPathComponent("work/folder-stage/\(safeFolder)", isDirectory: true)
        if fm.fileExists(atPath: stageRoot.path) { try fm.removeItem(at: stageRoot) }
        let albumDir = stageRoot.appendingPathComponent(safeFolder, isDirectory: true)
        try fm.createDirectory(at: albumDir, withIntermediateDirectories: true)

        // Cover priority: user custom cover -> folder cover.jpg/png -> keep each track's artwork
        let coverCandidates = ["cover.jpg", "cover.jpeg", "cover.png", "folder.jpg", "folder.png"]
        let sharedCover: URL? = customCoverURL.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil }
            ?? coverCandidates.map { folder.appendingPathComponent($0) }.first { fm.fileExists(atPath: $0.path) }
        if let sharedCover {
            let ext = sharedCover.pathExtension.isEmpty ? "jpg" : sharedCover.pathExtension.lowercased()
            try? fm.copyItem(at: sharedCover, to: albumDir.appendingPathComponent("cover.\(ext)"))
        }

        let ffmpegPath = (try? NativeAudioTools.tool("ffmpeg"))?.path

        var staged: [(url: URL, root: URL)] = []
        for (idx, sourceURL) in urls.enumerated() {
            try Task.checkCancellation()
            progress?(idx + 1, urls.count, sourceURL.deletingPathExtension().lastPathComponent)
            let ext = sourceURL.pathExtension
            let dest = albumDir.appendingPathComponent(sourceURL.lastPathComponent)
            if let ffmpegPath, ["m4a", "flac", "mp3", "aac", "alac", "aiff", "aif"].contains(ext.lowercased()) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: ffmpegPath)
                var args = [
                    "-nostdin", "-v", "error", "-y",
                    "-i", sourceURL.path
                ]
                if let sharedCover {
                    args += ["-i", sharedCover.path, "-map", "0:a", "-map", "1:v", "-c", "copy", "-disposition:v:0", "attached_pic"]
                } else {
                    args += ["-map", "0", "-c", "copy"]
                }
                args += [
                    "-metadata", "album=\(albumName)",
                    "-metadata", "album_artist=\(albumName)",
                    "-metadata", "track=\(idx + 1)/\(urls.count)",
                    dest.path
                ]
                proc.arguments = args
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 && fm.fileExists(atPath: dest.path) {
                    staged.append((url: dest, root: stageRoot))
                    continue
                }
            }
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: sourceURL, to: dest)
            staged.append((url: dest, root: stageRoot))
        }
        return staged
    }

    func importSelectedFolder() {
        guard !busy, !importing, !loadingLocalState, !shutDown else { return }
        guard let folder = selectedFolderURL else {
            chooseImportFolder()
            return
        }
        refreshDevice()
        guard let target = device else { return }
        guard target.canImport else {
            fail("设备暂时无法导入", "请确认 iPod 已以可写方式挂载后重试。")
            return
        }
        if needsNativeInitialization {
            nativeInitializationAcknowledged = false
            selectedProfileID = target.identity.profile?.id ?? IPodKnowledge.defaultImportProfileID
            if !target.identity.allowsManualProfile(selectedProfileID), target.identity.profileID != selectedProfileID {
                selectedProfileID = IPodKnowledge.profiles.first(where: { target.identity.allowsManualProfile($0.id) })?.id ?? ""
            }
            nativePresentation = .initialize(NativeInitializationRequest(device: target))
            return
        }
        guard let mode = resolvedImportMode else {
            fail("导入方式不可用", "设备未检测到所选音乐库，请切换导入方式。")
            return
        }
        let rawAlbumName = coverFlowAlbumName.trimmingCharacters(in: .whitespacesAndNewlines)
        let folderName = rawAlbumName.isEmpty ? folder.lastPathComponent : rawAlbumName
        let customCover = coverFlowCustomCoverURL
        let presentation = folderPresentation
        let directory = root
        let session = generation
        importing = true; failed = false; percent = 0; queue = nil; completed = 0; skipped = 0
        phase = presentation == .coverFlowAlbum ? "生成 Cover Flow 合集" : "扫描文件夹"
        taskTitle = folderName
        taskDetail = presentation == .coverFlowAlbum
            ? "正在生成不伤原文件的 Cover Flow 专辑副本并核对设备曲库"
            : "正在核对曲目规格与设备已有曲库，预览后再确认写入"

        if mode == .native {
            workflow = Task {
                do {
                    let plan = try await Task.detached(priority: .userInitiated) { [self] in
                        let urls = Self.scanAudioFiles(in: folder)
                        guard !urls.isEmpty else {
                            throw NSError(domain: "MusicBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "所选文件夹里没有找到可导入的音频文件。"])
                        }
                        let filePairs: [(url: URL, root: URL)]
                        if presentation == .coverFlowAlbum {
                            filePairs = try Self.stageCoverFlowAlbumCopies(
                                urls: urls,
                                folder: folder,
                                albumName: folderName,
                                customCoverURL: customCover,
                                workRoot: directory
                            ) { current, total, trackName in
                                DispatchQueue.main.async { [self] in
                                    guard self.generation == session, self.importing, !self.shutDown else { return }
                                    self.percent = Double(current) / Double(max(1, total)) * 45.0
                                    self.taskDetail = "准备 Cover Flow 专辑副本 · \(current) / \(total)：\(trackName)"
                                }
                            }
                        } else {
                            let parentRoot = folder.deletingLastPathComponent()
                            filePairs = urls.map { (url: $0, root: parentRoot) }
                        }
                        let syntheticPlaylist: PlaylistSelection? = presentation == .playlistOnly ? PlaylistSelection(
                            id: "folder-" + folderName,
                            name: folderName,
                            sourceURL: folder,
                            coverURL: folder,
                            tracks: urls.map { PlaylistSong(title: $0.deletingPathExtension().lastPathComponent, artist: "") }
                        ) : nil
                        return try NativeIPodImporter(root: directory).prepare(
                            files: filePairs,
                            device: target,
                            missing: 0,
                            playlist: syntheticPlaylist
                        ) { detail in
                            DispatchQueue.main.async { [self] in
                                guard self.generation == session, self.importing, !self.shutDown else { return }
                                self.taskDetail = detail
                                if let r = detail.range(of: "(\\d+)\\s*/\\s*(\\d+)", options: .regularExpression) {
                                    let nums = detail[r].split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                                    if nums.count == 2, nums[1] > 0 {
                                        let base = presentation == .coverFlowAlbum ? 45.0 : 5.0
                                        let span = presentation == .coverFlowAlbum ? 48.0 : 88.0
                                        self.percent = max(self.percent, base + Double(nums[0]) / Double(nums[1]) * span)
                                    }
                                }
                            }
                        }
                    }.value
                    guard !shutDown, generation == session else { return }
                    importing = false
                    refreshDevice()
                    guard device?.matchesImportTarget(plan.device) == true else { throw NativeImportError.libraryChanged }
                    nativeTask = NativeImportTask(plan: plan)
                    queue = nativeTask?.total; phase = "等待确认原生导入"
                    taskTitle = "预计新增 \(plan.summary.additions) 首 · 已有 \(plan.summary.existing) 首"
                    let sameSpecConverted = plan.assessment?.sameSpecCount ?? 0
                    if sameSpecConverted > 0 {
                        taskDetail = "预览已完成，尚未写入设备（其中 \(sameSpecConverted) 首无损已在临时副本中无损封装为 ALAC，原文件未改动）"
                        log("文件夹原生预览：\(sameSpecConverted) 首 FLAC/无损已在临时隔离副本中无损转换为 ALAC（不动电脑原文件）。")
                    } else {
                        taskDetail = "预览已完成，尚未写入设备"
                    }
                    if plan.sysInfoRepaired {
                        log("已按当前机型配置补齐设备 SysInfo 型号标识，原生引擎已启用 ALAC 无损直拷与封面支持。")
                    }
                    if plan.skippedExisting > 0 {
                        let sample = plan.skippedExistingTracks.prefix(3).joined(separator: "、")
                        let suffix = plan.skippedExistingTracks.count > 3 ? " 等" : ""
                        log("文件夹原生预览增量去重：跳过设备已有 \(plan.skippedExisting) 首（不修改旧歌元数据）：\(sample)\(suffix)")
                    }
                    if plan.sourceCount == 0 {
                        if let blocked = plan.assessment?.blocked, !blocked.isEmpty, plan.assessment?.pending.isEmpty == true {
                            let sample = blocked.prefix(3).map { "\($0.url.lastPathComponent)（\($0.reason)）" }.joined(separator: "；")
                            let suffix = blocked.count > 3 ? " 等共 \(blocked.count) 首" : ""
                            fail("文件夹原生导入预览未完成", "所选曲目暂不支持原生直拷：\(sample)\(suffix)。建议先转换为 16bit / 44.1–48kHz ALAC (.m4a) 或 MP3 后再导入，或改用 Rockbox 模式。")
                        } else {
                            phase = "没有首轮兼容歌曲，等待选择"
                            nativeReview = NativeConversionReview(plan: plan, imported: 0, existing: 0)
                        }
                    } else {
                        nativePlan = plan
                    }
                } catch {
                    guard !shutDown, generation == session else { return }
                    importing = false
                    fail("文件夹原生导入预览未完成", error.localizedDescription)
                }
            }
            return
        }

        // Rockbox folder import
        workflow = Task {
            do {
                do {
                    try await Task.detached(priority: .utility) { try IPodImporter().validateFilesystem(on: target) }.value
                } catch {
                    importing = false
                    deviceIOFailure = true
                    fail("iPod 目录无法读取", "已停止导入。请安全弹出后重新连接；若仍有输入/输出错误，请先检查设备文件系统。")
                    return
                }
                let preview = try await Task.detached(priority: .userInitiated) {
                    let urls = Self.scanAudioFiles(in: folder)
                    guard !urls.isEmpty else {
                        throw NSError(domain: "MusicBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "所选文件夹里没有找到可导入的音频文件。"])
                    }
                    let pairs: [(url: URL, root: URL)]
                    if presentation == .coverFlowAlbum {
                        pairs = try Self.stageCoverFlowAlbumCopies(
                            urls: urls,
                            folder: folder,
                            albumName: folderName,
                            customCoverURL: customCover,
                            workRoot: directory
                        ) { current, total, trackName in
                            DispatchQueue.main.async { [self] in
                                guard self.generation == session, self.importing, !self.shutDown else { return }
                                self.percent = Double(current) / Double(max(1, total)) * 80.0
                                self.taskDetail = "准备 Cover Flow 专辑副本 · \(current) / \(total)：\(trackName)"
                            }
                        }
                    } else {
                        let parentRoot = folder.deletingLastPathComponent()
                        pairs = urls.map { (url: $0, root: parentRoot) }
                    }
                    return try IPodImporter().preview(
                        pairs,
                        device: target,
                        playlistName: presentation == .playlistOnly ? folderName : nil,
                        playlistID: presentation == .playlistOnly ? ("folder-" + folderName) : nil,
                        missing: 0
                    )
                }.value
                guard !shutDown, generation == session else { return }
                importing = false
                refreshDevice()
                guard device?.matchesImportTarget(target) == true else {
                    fail("设备状态已变化", "导入前设备发生变化，已取消本次写入。")
                    return
                }
                rockboxPreview = preview
                phase = "等待确认 Rockbox 导入"
                taskTitle = "\(folderName) · 可处理 \(preview.ready.count) 首"
                taskDetail = "预览已完成，确认后才会写入设备"
            } catch {
                guard !shutDown, generation == session else { return }
                importing = false
                fail("文件夹导入预览未完成", error.localizedDescription)
            }
        }
    }

    func importMusic() {
        guard !busy, !importing, !loadingLocalState, !shutDown else { return }
        refreshDevice()
        guard let target = device else { return }
        guard target.canImport else {
            fail("设备暂时无法导入", "请确认 iPod 已以可写方式挂载后重试。")
            return
        }
        if needsNativeInitialization {
            nativeInitializationAcknowledged = false
            selectedProfileID = target.identity.profile?.id ?? IPodKnowledge.defaultImportProfileID
            if !target.identity.allowsManualProfile(selectedProfileID), target.identity.profileID != selectedProfileID {
                selectedProfileID = IPodKnowledge.profiles.first(where: { target.identity.allowsManualProfile($0.id) })?.id ?? ""
            }
            nativePresentation = .initialize(NativeInitializationRequest(device: target))
            return
        }
        guard let mode = resolvedImportMode else {
            fail("导入方式不可用", "设备未检测到所选音乐库，请切换导入方式。")
            return
        }
        if PlaylistSource.identify(source) == .netease {
            let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
            let range = text.range(of: "[?&]id=([0-9]+)(?:[&#]|$)", options: .regularExpression)
            let currentID = range.map { String(text[$0]).dropFirst(4).prefix { $0.isNumber } }
            guard let playlist = selectedPlaylist, let currentID, String(currentID) == playlist.id,
                  let sourceLink = PlaylistSource.extractURL(text), sourceLink.host?.lowercased() == "music.163.com",
                  (sourceLink.path == playlist.sourceURL.path || (sourceLink.fragment ?? "").hasPrefix(playlist.sourceURL.path)) else {
                fail("歌单归属未确认", "请先下载当前链接对应的歌单，避免把旧歌单或其他专辑混入。")
                return
            }
        }
        if mode == .rockbox && PlaylistSource.identify(source) == .apple {
            fail("Apple Music 歌单顺序尚未确认", "当前版本无法可靠取得该链接的完整歌单顺序，因此不会把整个下载目录当作这份歌单导入。")
            return
        }
        if mode == .native { previewNativeImport(to: target); return }
        importing = true; failed = false; percent = 0; queue = nil; completed = 0; skipped = 0
        phase = "1/4 · 扫描歌曲"; taskTitle = "正在统计下载目录中的歌曲"
        taskDetail = "先检查歌曲与目标，预览后再开始导入"
        let session = generation
        let directory = root
        let playlist = selectedPlaylist
        let coverMaxPixel = ipodCover256 ? 256 : 600
        workflow = Task {
          do {
            do {
                try await Task.detached(priority: .utility) { try IPodImporter().validateFilesystem(on: target) }.value
            } catch {
                importing = false
                deviceIOFailure = true
                fail("iPod 目录无法读取", "已停止导入。请安全弹出后重新连接；若仍有输入/输出错误，请先检查设备文件系统。")
                return
            }
            if let playlist {
                phase = "1/4 · 准备歌单"; taskTitle = playlist.name
                taskDetail = "只处理这份歌单中的歌曲，并保留各自的原始封面"
            }
            let result = try await Task.detached(priority: .userInitiated) { [self] in
                let service = IPodImporter()
                var prepared: PreparedPlaylist?
                if let playlist {
                    prepared = try PlaylistLibrary(root: directory).prepare(playlist, coverData: Data(), coverMaxPixel: coverMaxPixel) { current, total, detail in
                        DispatchQueue.main.async { [self] in
                            guard self.importing, !self.shutDown, self.generation == session else { return }
                            self.phase = "1/4 · 准备歌单"
                            self.taskTitle = "\(playlist.name) · \(current) / \(total)"
                            self.taskDetail = detail + "；电脑原文件保持原专辑信息"
                            let fraction = Double(current) / Double(max(1, total))
                            self.percent = max(self.percent, detail.hasPrefix("核对") ? 10 * fraction : 10 + 15 * fraction)
                        }
                    }
                }
                return try service.preview(prepared?.files ?? service.audioFiles(in: directory), device: target,
                                           playlistName: playlist?.name, playlistID: playlist?.id, missing: prepared?.missing ?? 0)
            }.value
            guard !shutDown, generation == session else { return }
            importing = false
            phase = "等待确认"; taskTitle = "Rockbox 导入预览已就绪"
            taskDetail = "确认后才写入设备"
            rockboxPreview = result
          } catch {
            guard !shutDown, generation == session else { return }
            importing = false
            if IPodImporter.isDeviceIOError(error) { deviceIOFailure = true }
            fail("导入预览未完成", error.localizedDescription)
          }
        }
    }

    func cancelRockboxPreview() {
        rockboxPreview = nil
        phase = "已取消"; taskTitle = "导入已取消"; taskDetail = "设备内容未更改"
    }

    func confirmRockboxImport(_ preview: RockboxImportPreview) {
        guard rockboxPreview?.id == preview.id, !busy, !importing, !shutDown else { return }
        refreshDevice()
        guard device?.matchesImportTarget(preview.device) == true, resolvedImportMode == .rockbox else {
            rockboxPreview = nil; fail("设备已变化", "请重新选择设备并预览。")
            return
        }
        rockboxPreview = nil
        importing = true; failed = false
        let target = preview.device, session = generation
        workflow = Task {
          do {
            let report = try await Task.detached(priority: .userInitiated) { [self] in
                let service = IPodImporter()
                try service.validatePreview(preview)
                let signatures = Dictionary(preview.ready.compactMap { item in item.signature.map { (item.url, $0) } }, uniquingKeysWith: { first, _ in first })
                let playlistID = preview.missing == 0 && preview.ready.count == preview.items.count ? preview.playlistID : nil
                return service.importFiles(preview.ready.map { (url: $0.url, root: $0.root) }, to: target, expectedSignatures: signatures, playlistID: playlistID, playlistName: preview.playlistName) { progress in
                    DispatchQueue.main.async { [self] in
                        guard self.importing, !self.shutDown, self.generation == session else { return }
                        self.queue = progress.total
                        self.completed = progress.imported
                        self.skipped = progress.existing
                        self.percent = progress.fraction * 100
                        switch progress.stage {
                        case .copying:
                            self.phase = "2/4 · 检查并复制"
                            self.taskTitle = "已处理 \(progress.processed) / \(progress.total) 首 · 剩余 \(max(0, progress.total - progress.processed)) 首"
                            self.taskDetail = "\(progress.filename) · 新增 \(progress.imported) 首，已有 \(progress.existing) 首；请保持连接"
                        case .covers:
                            self.phase = "2/4 · 整理封面"
                            self.taskTitle = "歌曲处理完毕，正在整理专辑封面"
                            self.taskDetail = "接下来校验设备文件；请保持 iPod 连接"
                        case .verifying:
                            self.phase = "3/4 · 校验设备文件"
                            self.taskTitle = "正在确认设备中的歌曲可读取"
                            self.taskDetail = "\(progress.filename) · 读取检查不能代替设备播放验证"
                        case .library:
                            self.phase = "4/4 · 整理导入结果"
                            self.taskTitle = "正在准备设备端更新提示"
                            self.taskDetail = "保留现有 Rockbox 设置"
                        }
                    }
                }
            }.value
            guard !shutDown, generation == session else { return }
            let missing = preview.missing
            let excluded = preview.items.count - preview.ready.count
            if report.interrupted {
                importing = false
                completed = report.imported; queue = report.sourceFiles
                fail("导入已中断", "已新增 \(report.imported) 首，未处理 \(max(0, report.sourceFiles - report.processedFiles)) 首。请查看记录并重新预览；原文件和旧副本均保留。")
                for message in report.messages { log(message) }
                return
            }
            importing = false; phase = "导入完成"; percent = 100
            queue = report.sourceFiles; completed = report.imported
            skipped = report.alreadyPresent + report.skippedUnplayable + missing + excluded
            taskTitle = "已导入 \(report.imported) 首歌曲"
            taskDetail = "预览中未导入 \(excluded) 首 · 跳过 \(report.skippedUnplayable) 首 · 失败 \(report.failedFiles) 首"
            if let instruction = report.libraryInstruction {
                taskDetail = instruction
                log(instruction)
            }
            log("导入结束：\(report.imported) 首新增，\(report.alreadyPresent) 首已存在，\(report.skippedUnplayable) 首跳过，\(report.failedFiles) 首失败。")
            if excluded > 0 {
                phase = "导入结束 · 有未处理歌曲"
                log("预览中有 \(excluded) 首未复制；同名文件、无法确认的音频和冲突均已保留。")
            }
            if preview.playlistID != nil && (excluded > 0 || missing > 0) { log("存在未匹配或未复制的歌曲，本次未生成完整 M3U8 歌单。") }
            if missing > 0 {
                log("\(missing) 首未找到唯一且版本一致的本地文件，未混入其他歌曲。")
                phase = "导入完成 · 有跳过"
                taskTitle = "已复制 \(report.imported) 首 · \(missing) 首未匹配"
            }
            if report.warningCount > 0 {
                phase = "导入结束 · 有提示"
                taskDetail = "\(report.warningCount) 项需要检查；已有设备文件不会被覆盖"
                log("有 \(report.warningCount) 项导入或音频检查提示；同名但内容不同的文件会保留。")
                for message in report.messages { log(message) }
            }
          } catch {
            guard !shutDown, generation == session else { return }
            importing = false
            if IPodImporter.isDeviceIOError(error) { deviceIOFailure = true }
            fail("Rockbox 导入未完成", error.localizedDescription)
          }
        }
    }

    private func previewNativeImport(to target: IPodDevice) {
        importing = true; failed = false; percent = 0; queue = nil; completed = 0; skipped = 0
        phase = "准备原生导入"; taskTitle = "正在核对歌曲与原生音乐库"
        taskDetail = "预览完成后再由你确认写入"
        let directory = root, playlist = selectedPlaylist, session = generation
        workflow = Task {
            do {
                let plan = try await Task.detached(priority: .userInitiated) { [self] in
                    let selected = try PlaylistLibrary(root: directory).nativeFiles(for: playlist)
                    var plan = try NativeIPodImporter(root: directory).prepare(files: selected.files, device: target, missing: selected.missing, playlist: playlist) { detail in
                        DispatchQueue.main.async { [self] in
                            guard self.generation == session, self.importing, !self.shutDown else { return }
                            self.taskDetail = detail
                        }
                    }
                    plan.unmatchedSongs = selected.unmatched
                    return plan
                }.value
                guard !shutDown, generation == session else { return }
                importing = false
                refreshDevice()
                guard device?.matchesImportTarget(plan.device) == true else { throw NativeImportError.libraryChanged }
                nativeTask = NativeImportTask(plan: plan)
                queue = nativeTask?.total; phase = "等待确认原生导入"
                taskTitle = "预计新增 \(plan.summary.additions) 首 · 已有 \(plan.summary.existing) 首"
                let sameSpecConverted = plan.assessment?.sameSpecCount ?? 0
                if sameSpecConverted > 0 {
                    taskDetail = "预览已完成，尚未写入设备（其中 \(sameSpecConverted) 首无损已在临时副本中无损封装为 ALAC，原文件未改动）"
                    log("原生预览：\(sameSpecConverted) 首 FLAC/无损已在临时隔离副本中无损转换为 ALAC（不动电脑原文件）。")
                } else {
                    taskDetail = "预览已完成，尚未写入设备"
                }
                if plan.sysInfoRepaired {
                    log("已按当前机型配置补齐设备 SysInfo 型号标识，原生引擎已启用 ALAC 无损直拷与封面支持。")
                }
                if plan.skippedExisting > 0 {
                    let sample = plan.skippedExistingTracks.prefix(3).joined(separator: "、")
                    let suffix = plan.skippedExistingTracks.count > 3 ? " 等" : ""
                    log("原生预览增量去重：跳过设备已有 \(plan.skippedExisting) 首（不修改旧歌元数据）：\(sample)\(suffix)")
                }
                if plan.sourceCount == 0 {
                    if let blocked = plan.assessment?.blocked, !blocked.isEmpty, plan.assessment?.pending.isEmpty == true {
                        let sample = blocked.prefix(3).map { "\($0.url.lastPathComponent)（\($0.reason)）" }.joined(separator: "；")
                        let suffix = blocked.count > 3 ? " 等共 \(blocked.count) 首" : ""
                        fail("原生导入预览未完成", "所选曲目暂不支持原生直拷：\(sample)\(suffix)。建议先转换为 16bit / 44.1–48kHz ALAC (.m4a) 或 MP3 后再导入，或改用 Rockbox 模式。")
                    } else {
                        phase = "没有首轮兼容歌曲，等待选择"
                        nativeReview = NativeConversionReview(plan: plan, imported: 0, existing: 0)
                    }
                } else { nativePlan = plan }
            } catch {
                guard !shutDown, generation == session else { return }
                importing = false; fail("原生导入预览未完成", error.localizedDescription)
            }
        }
    }

    func cancelNativeImport() {
        nativePlan = nil
        nativeTask?.stage = "已取消；没有写入设备"
        phase = "已取消原生导入"; taskTitle = "没有写入设备"; taskDetail = "可重新选择导入方式"
    }

    func confirmNativeImport(_ plan: NativeImportPlan) {
        guard nativePlan?.id == plan.id, !busy, !importing, !shutDown else { return }
        refreshDevice()
        guard device?.matchesImportTarget(plan.device) == true else { cancelNativeImport(); return }
        nativePlan = nil; importing = true; failed = false; percent = 0
        nativeTask?.stage = "首轮导入中"
        nativeTask?.writeVerified = false
        phase = "原生导入"; taskTitle = "正在备份并导入原生音乐库"
        let directory = root, session = generation
        workflow = Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) { [self] in
                    try NativeIPodImporter(root: directory).execute(plan) { detail in
                        DispatchQueue.main.async { [self] in
                            guard self.generation == session, self.importing, !self.shutDown else { return }
                            self.updateNativeProgress(detail)
                        }
                    }
                }.value
                guard !shutDown, generation == session else { return }
                importing = false; percent = 100; completed = result.completed
                nativeTask?.imported = result.completed; nativeTask?.existing = result.existing
                nativeTask?.playlistCount = result.playlistCount; nativeTask?.writeVerified = true
                if let backup = result.backup { nativeTask?.backups.append(backup) }
                nativeTask?.stage = "首轮设备文件与数据库已核对；实机播放待确认"
                if let assessment = plan.assessment {
                    let ready = Set(assessment.ready.map(\.id))
                    if var task = nativeTask {
                        for index in task.entries.indices where ready.contains(task.entries[index].id) { task.entries[index].status = "首轮设备核对完成" }
                        nativeTask = task
                    }
                }
                skipped = result.existing + plan.missing
                phase = "原生导入完成"
                taskTitle = "新增 \(result.completed) 首 · 已有 \(result.existing) 首"
                taskDetail = "请安全弹出，在 iPod 原生音乐菜单检查播放。"
                if plan.missing > 0 { taskDetail += "\(plan.missing) 首未匹配，未导入。" }
                if let backup = result.backup { log("原生同步引擎报告完成；数据库备份：\(backup.path)") }
                else { log("歌曲均已存在，本次没有写入原生音乐库。") }
                if let assessment = plan.assessment, !assessment.pending.isEmpty || !assessment.blocked.isEmpty {
                    phase = "兼容歌曲已处理，等待选择"
                    percent = 0
                    taskDetail = "待转换 \(assessment.pending.count) 首 · 无法确认 \(assessment.blocked.count) 首"
                    nativeReview = NativeConversionReview(plan: plan, imported: result.completed, existing: result.existing)
                    nativeTask?.stage = "首轮已完成，等待选择剩余歌曲"
                }
            } catch {
                guard !shutDown, generation == session else { return }
                importing = false; fail("原生导入未完成", error.localizedDescription)
                nativeTask?.stage = "首轮未确认完成：" + error.localizedDescription
                nativeTask?.writeVerified = false
                if FileManager.default.fileExists(atPath: plan.backupURL.path) { nativeTask?.backups.append(plan.backupURL) }
                log("原生导入未确认成功；备份位置（若已生成）：\(plan.backupURL.path)")
            }
        }
    }

    func skipNativeConversions(_ review: NativeConversionReview) {
        guard nativeReview?.id == review.id else { return }
        nativeReview = nil
        phase = "本轮导入结束 · 有跳过"; percent = 100
        completed = review.imported
        skipped = review.existing + review.pending.count + review.blocked.count + review.plan.missing
        queue = (review.plan.assessment?.items.count ?? review.plan.sourceCount) + review.plan.missing
        taskTitle = "已新增 \(review.imported) 首 · 已有 \(review.existing) 首"
        taskDetail = "未转换 \(review.pending.count) 首 · 未确认 \(review.blocked.count) 首 · 未匹配 \(review.plan.missing) 首"
        nativeTask?.stage = "本轮结束；\(review.pending.count) 首由用户选择不转换，实机播放待确认"
    }

    func convertNativeSelections(_ review: NativeConversionReview, selectedIDs: Set<String>) {
        guard nativeReview?.id == review.id, !busy, !importing, !shutDown else { return }
        let selected = review.pending.filter { selectedIDs.contains($0.id) && $0.target != nil }
        guard !selected.isEmpty else { return }
        refreshDevice()
        guard device?.matchesImportTarget(review.plan.device) == true else { nativeReview = nil; fail("设备已变化", "请重新连接并预览。"); return }
        nativeReview = nil; importing = true; failed = false; percent = 0
        nativeTask?.writeVerified = false
        nativeTask?.stage = "正在生成所选兼容副本；保留首轮已确认结果"
        phase = "转换所选歌曲"; taskTitle = "保留原文件，生成兼容 ALAC 副本"
        let directory = root, session = generation
        workflow = Task {
            do {
                let outcome = try await Task.detached(priority: .userInitiated) { [self] in
                    let base = directory.appendingPathComponent("work/native-conversions/\(UUID().uuidString)")
                    var ready: [(url: URL, root: URL)] = [], notices: [String] = []
                    var failures = 0
                    var entries: [NativeTaskEntry] = []
                    for (index, item) in selected.enumerated() {
                        let destination = base.appendingPathComponent(String(index))
                            .appendingPathComponent(item.url.deletingPathExtension().lastPathComponent + ".m4a")
                        do {
                            let gain = try NativeAudioTools.convert(item, to: destination, target: item.target!)
                            ready.append((destination, base))
                            notices.append("已生成兼容副本：\(item.url.lastPathComponent) → \(item.target!.description)"
                                + (item.spec?.rate != item.target?.rate ? "；" + NativeAudioTools.resamplerName : "")
                                + (gain > 0 ? "；为避免削波降低 \(String(format: "%.2f", gain)) dB" : ""))
                            entries.append(NativeTaskEntry(original: item.url, sourceSpec: item.spec?.description ?? "未知",
                                targetSpec: item.target!.description, status: "兼容副本设备核对完成",
                                detail: "降低规格的 ALAC 副本；保留最高规格原文件。"
                                    + (item.spec?.rate != item.target?.rate ? NativeAudioTools.resamplerName + "；" : "采样率保持；")
                                    + "最终 16-bit 量化使用 TPDF 抖动。"
                                    + (gain > 0 ? "防削波衰减 \(String(format: "%.2f", gain)) dB。" : ""), converted: destination))
                        } catch {
                            failures += 1
                            notices.append("转换未完成：\(item.url.lastPathComponent)；\(error.localizedDescription)")
                            entries.append(NativeTaskEntry(original: item.url, sourceSpec: item.spec?.description ?? "未知",
                                targetSpec: item.target?.description ?? "未知", status: "转换失败", detail: error.localizedDescription))
                        }
                        DispatchQueue.main.async { [self] in
                            guard self.generation == session, self.importing, !self.shutDown else { return }
                            self.taskDetail = "转换检查 \(index + 1) / \(selected.count) 首"
                            self.nativeTask?.stage = self.taskDetail
                            self.percent = Double(index + 1) / Double(selected.count) * 65
                        }
                    }
                    guard !ready.isEmpty else { return (Optional<NativeImportResult>.none, notices, failures, entries) }
                    let service = NativeIPodImporter(root: directory)
                    let convertedPlan = try service.prepare(files: ready, device: review.plan.device, missing: 0, playlist: review.plan.playlist) { _ in }
                    guard convertedPlan.sourceCount == ready.count else { throw NativeImportError.invalidPlan }
                    let result = try service.execute(convertedPlan) { detail in
                        DispatchQueue.main.async { [self] in
                            guard self.generation == session, self.importing, !self.shutDown else { return }
                            self.updateNativeProgress(detail)
                        }
                    }
                    return (Optional(result), notices, failures, entries)
                }.value
                guard !shutDown, generation == session else { return }
                let (result, notices, failures, entries) = outcome
                importing = false; percent = 100
                completed = review.imported + (result?.completed ?? 0)
                let existing = review.existing + (result?.existing ?? 0)
                let unselected = review.pending.count - selected.count
                nativeTask?.imported = completed; nativeTask?.existing = existing
                nativeTask?.pending = unselected; nativeTask?.conversionFailures = failures
                nativeTask?.playlistCount = result?.playlistCount ?? nativeTask?.playlistCount
                nativeTask?.writeVerified = result != nil || review.imported > 0 || review.existing > 0
                for entry in entries {
                    if let index = nativeTask?.entries.firstIndex(where: { $0.id == entry.id }) { nativeTask?.entries[index] = entry }
                }
                if let backup = result?.backup { nativeTask?.backups.append(backup) }
                nativeTask?.stage = failures == 0 ? "两阶段设备写入核对完成；实机播放待确认" : "兼容歌曲已保留；有转换失败，实机播放待确认"
                skipped = existing + unselected + review.blocked.count + review.plan.missing + failures
                queue = (review.plan.assessment?.items.count ?? review.plan.sourceCount) + review.plan.missing
                phase = failures == 0 ? "本轮原生导入结束" : "本轮导入结束 · 有失败"
                failed = failures > 0
                taskTitle = "已新增 \(completed) 首 · 已有 \(existing) 首"
                taskDetail = "转换失败 \(failures) 首 · 未转换 \(unselected) 首 · 未确认 \(review.blocked.count) 首 · 未匹配 \(review.plan.missing) 首"
                for notice in notices { log(notice) }
                if let backup = result?.backup { log("转换阶段数据库备份：" + backup.path) }
            } catch {
                guard !shutDown, generation == session else { return }
                importing = false; completed = review.imported
                nativeTask?.writeVerified = false
                nativeTask?.stage = "转换阶段未确认完成；首轮已导入歌曲保留。" + error.localizedDescription
                fail("转换阶段未确认完成", "首轮新增 \(review.imported) 首已保留；\(error.localizedDescription)")
            }
        }
    }

    func rebuildMediaLibrary() {
        refreshDevice()
        guard canImport, let target = device, target.isRockbox else { return }
        importing = true; failed = false; percent = 0
        phase = "备份媒体库"; taskTitle = "正在备份并重置旧专辑索引"
        taskDetail = "音乐文件保留；完成后需要在 iPod「数据库」初始化"
        let session = generation
        let backup = root.appendingPathComponent("work/device-database-backups/\(UUID().uuidString)")
        workflow = Task {
            do {
                let count = try await Task.detached(priority: .utility) {
                    try IPodImporter().resetDatabase(on: target, backupDirectory: backup)
                }.value
                guard !shutDown, generation == session else { return }
                importing = false; percent = 100; phase = "等待 iPod 初始化"
                taskTitle = "旧索引已备份，等待设备建立新媒体库"
                taskDetail = "安全弹出并重启，在 iPod「数据库」初始化；完成后再打开 Cover Flow"
                log("已备份 \(count) 个数据库索引；音乐文件保留。")
                log(taskDetail)
            } catch {
                guard !shutDown, generation == session else { return }
                importing = false
                if IPodImporter.isDeviceIOError(error) { deviceIOFailure = true }
                fail("媒体库重置未完成", error.localizedDescription)
            }
        }
    }

    func dismissFailure() {
        failed = false
    }

    func fail(_ title: String, _ detail: String) {
        progressMonitor?.cancel()
        busy = false; failed = true; phase = "需要检查"; taskTitle = title; taskDetail = detail
        log(detail.isEmpty ? title : "\(title)：\(detail)")
    }

    /// Removes orphaned temporary download artifacts (such as `cover.tmp-1269792031`
    /// or `*.part`) inside downloader output folders after a download process exits,
    /// without touching legitimate audio files or `cover.jpg`.
    @discardableResult
    nonisolated static func cleanupStaleTemporaryFiles(in root: URL) -> [URL] {
        let fm = FileManager.default
        let downloadFolders = [
            "AM-DL downloads",
            "AM-DL-Atmos downloads",
            "AM-DL-AAC downloads",
            "AM-DL-MV downloads"
        ]
        var removed: [URL] = []
        for folderName in downloadFolders {
            let folder = root.appendingPathComponent(folderName, isDirectory: true)
            guard fm.fileExists(atPath: folder.path),
                  let enumerator = fm.enumerator(
                    at: folder,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                  ) else { continue }
            var candidates: [URL] = []
            for case let fileURL as URL in enumerator {
                let isRegular = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                guard isRegular, DownloadLoopGuard.isTemporaryDownloadArtifact(fileURL) else { continue }
                candidates.append(fileURL)
            }
            for stale in candidates {
                do {
                    try fm.removeItem(at: stale)
                    removed.append(stale)
                } catch {
                    continue
                }
            }
        }
        return removed
    }

    nonisolated static func runtimeLogFile(in root: URL) -> URL {
        root.appendingPathComponent("work/logs/runtime.log")
    }

    private static let logTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private func loadPersistedLogs() {
        let file = Self.runtimeLogFile(in: root)
        guard let text = try? String(contentsOf: file, encoding: .utf8) else {
            logs = ["Music Bridge 已就绪（暂无上次运行记录）"]
            return
        }
        let previous = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !previous.isEmpty else {
            logs = ["Music Bridge 已就绪（暂无上次运行记录）"]
            return
        }
        let retained = Array(previous.suffix(120))
        logs = retained + ["—— 以上为上次运行记录 ——", "[\(Self.logTimeFormatter.string(from: Date()))] Music Bridge 已就绪"]
    }

    private func persistLogs() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path) else { return }
        let file = Self.runtimeLogFile(in: root)
        let snapshot = logs.filter { $0 != "—— 以上为上次运行记录 ——" }.suffix(200)
        let payload = snapshot.joined(separator: "\n") + "\n"
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? payload.write(to: file, atomically: true, encoding: .utf8)
    }

    func clearLogs() {
        let entry = "[\(Self.logTimeFormatter.string(from: Date()))] 已手动清空运行日志"
        logs = [entry]
        persistLogs()
    }

    func log(_ message: String) {
        let stamped = message.hasPrefix("[") ? message : "[\(Self.logTimeFormatter.string(from: Date()))] \(message)"
        logs.append(stamped)
        if logs.count > 300 { logs.removeFirst(logs.count - 300) }
        persistLogs()
    }

    func shutdown() {
        shutDown = true
        generation = UUID()
        deviceTimer?.invalidate()
        deviceTimer = nil
        deviceScanToken = UUID(); deviceScan?.cancel()
        localStateRestore?.cancel()
        localStateRestoreToken = UUID()
        workflow?.cancel(); runner.stop(); appleLoginPoll?.cancel(); wrapperWarmupTask?.cancel()
        progressMonitor?.cancel()
        observations.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observations.removeAll()
        nativeTaskWriter.flush()
        projectAccessURL?.stopAccessingSecurityScopedResource()
    }
}
