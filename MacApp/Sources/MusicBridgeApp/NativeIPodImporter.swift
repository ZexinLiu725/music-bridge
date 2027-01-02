import AVFoundation
import Foundation
import Darwin

enum NativeImportError: LocalizedError {
    case missingEngine, incompatibleEngine, invalidDevice, invalidPlan, invalidPlanDetail(String), libraryChanged, engineFailed, backupFailed
    var errorDescription: String? {
        switch self {
        case .missingEngine: return "尚未安装原生导入引擎。请到「设置 → 组件与服务」点「重新安装组件」后重试；Rockbox 导入仍可使用。"
        case .incompatibleEngine: return "原生导入需要 podkit 0.6.0，当前版本尚未适配，已停止。"
        case .invalidDevice: return "原生音乐库不可用或设备已变化。请确认 iPod 已挂载、可写，并已由官方工具初始化。"
        case .invalidPlan: return "导入计划无法确认，或包含对已有歌曲的修改，已停止写入。首版原生导入只支持新增歌曲。"
        case .invalidPlanDetail(let detail): return detail
        case .libraryChanged: return "设备音乐库或待导入文件已变化，请重新预览。"
        case .engineFailed: return "原生同步未完整成功。请保留连接并检查设备；数据库备份保存在 work/native-imports 中，勿立即重复导入。"
        case .backupFailed: return "原生数据库备份未通过，已停止写入。"
        }
    }
}

struct NativeImportPlan: Identifiable, Sendable {
    let id: UUID
    let device: IPodDevice
    let engine: URL
    let workspace: URL
    let sourceCount: Int
    let missing: Int
    let summary: NativePlanSummary
    let databaseFiles: [String: FileSignature]
    let stagedFiles: [String: FileSignature]
    var assessment: NativeAudioAssessment? = nil
    var playlist: PlaylistSelection? = nil
    var unmatchedSongs: [PlaylistSong] = []
    var stagedCount: Int? = nil
    var skippedExisting: Int = 0
    var skippedExistingTracks: [String] = []
    var sysInfoRepaired: Bool = false
    var backupURL: URL { workspace.appendingPathComponent("database-backup") }
}

struct NativePlanSummary: Equatable, Sendable {
    let additions: Int
    let existing: Int
    let conversions: Int
}

struct NativeImportResult: Sendable {
    let completed: Int
    let existing: Int
    let backup: URL?
    var playlistCount: Int? = nil
}

/// An external, version-pinned CLI boundary. Never changes global podkit config,
/// never passes --delete/--force-*/--check-artwork, and never runs on download completion.
struct NativeIPodImporter: Sendable {
    static let engineVersion = "0.6.0"
    let root: URL
    // Test seam only: the app always uses the real mount/UUID validation below.
    // No configuration or environment variable can enable this override.
    var mountValidator: (@Sendable (IPodDevice) throws -> Void)? = nil

    private static func isExecutableRegularFile(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else { return false }
        return FileManager.default.isExecutableFile(atPath: path)
    }

    static func engineEnvironmentPATH(
        appSupportDirectory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        resolvedFFmpegURL: URL? = try? NativeAudioTools.tool("ffmpeg")
    ) -> String {
        var dirs: [String] = []
        if let appSupportDirectory {
            dirs.append(appSupportDirectory.appendingPathComponent("MusicBridge/bin").path)
            dirs.append(appSupportDirectory.appendingPathComponent("MusicBridge").path)
        }
        if let ffmpegDir = resolvedFFmpegURL?.deletingLastPathComponent().path, !ffmpegDir.isEmpty {
            dirs.append(ffmpegDir)
        }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
    }

    static func friendlyEngineError(from raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.contains("ffmpeg not available") || lower.contains("ffmpeg not found") {
            return "缺少音频处理工具 ffmpeg（原生 iPod 导入预检必需）。请到「设置 → 组件与服务」点「一键安装 ffmpeg」后重试。"
        }
        return nil
    }

    static func resolveEngineURL(
        root: URL,
        appSupportDirectory: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
        bundleResourceURL: URL? = Bundle.main.url(forResource: "podkit", withExtension: nil)
    ) -> URL? {
        var candidates: [String] = []
        if let appSupportDirectory {
            candidates.append(appSupportDirectory.appendingPathComponent("MusicBridge/work/native-tools/podkit-0.6.0/podkit").path)
            candidates.append(appSupportDirectory.appendingPathComponent("MusicBridge/bin/podkit").path)
        }
        if let bundleResourceURL {
            candidates.append(bundleResourceURL.path)
            candidates.append(bundleResourceURL.appendingPathComponent("podkit").path)
        }
        candidates.append(root.appendingPathComponent("work/native-tools/podkit-0.6.0/podkit").path)
        candidates.append("/opt/homebrew/bin/podkit")
        candidates.append("/usr/local/bin/podkit")
        return candidates.first(where: { isExecutableRegularFile($0) }).map { URL(fileURLWithPath: $0) }
    }

    func engineURL() -> URL? {
        Self.resolveEngineURL(root: root)
    }

    func verifiedEngineURL() throws -> URL {
        guard let engine = engineURL() else { throw NativeImportError.missingEngine }
        let version = try run(engine, arguments: ["--version"], timeout: 15)
        guard version.status == 0,
              String(data: version.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == Self.engineVersion else {
            throw NativeImportError.incompatibleEngine
        }
        return engine
    }

    static func configuration(source: URL) -> String {
        // JSON basic-string escaping is also valid for these TOML paths.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let quoted = (try? encoder.encode(source.path)).flatMap { String(data: $0, encoding: .utf8) }
            ?? "\"\(source.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\""))\""
        return """
        version = 1
        quality = "max"
        artwork = true
        skipUpgrades = true
        checkArtwork = false
        cleanArtists = false
        [music.bridge]
        path = \(quoted)

        """
    }

    static func arguments(config: URL, device: IPodDevice, dryRun: Bool) -> [String] {
        ["--config", config.path, "--device", device.rootURL.path, "--json", "--no-color", "--no-tips",
         "sync", "--type", "music", "--collection", "bridge", "--skip-upgrades"] + (dryRun ? ["--dry-run"] : [])
    }

    func prepare(files: [(url: URL, root: URL)], device: IPodDevice, missing: Int, playlist: PlaylistSelection? = nil,
                 progress: @Sendable (String) -> Void) throws -> NativeImportPlan {
        guard let engine = engineURL() else { throw NativeImportError.missingEngine }
        try validate(device)
        let version = try run(engine, arguments: ["--version"], timeout: 15)
        guard version.status == 0,
              String(data: version.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == Self.engineVersion else {
            throw NativeImportError.incompatibleEngine
        }
        guard !files.isEmpty else { throw PlaylistLibraryError.noLocalTracks }
        var assessment = try NativeAudioPlanner().assess(files, device: device, progress: progress)
        let id = UUID()
        let workspace = root.appendingPathComponent("work/native-imports/\(id.uuidString)")
        let source = workspace.appendingPathComponent("music")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var stagedEntries: [(folder: URL, file: URL)] = []
        for (index, item) in assessment.ready.enumerated() {
            try Task.checkCancellation()
            let original = item.url
            guard try NativeAudioTools.signature(original) == item.signature else { throw NativeAudioError.changed }
            // Isolated local copies ensure the engine cannot modify the original downloads.
            let folder = source.appendingPathComponent(String(index))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent(item.disposition == .sameSpecALAC
                ? original.deletingPathExtension().lastPathComponent + ".m4a" : original.lastPathComponent)
            do {
            let before = try signature(original)
            if item.disposition == .sameSpecALAC, let spec = item.spec {
                _ = try NativeAudioTools.convert(item, to: destination,
                    target: NativeAudioSpec(codec: "alac", bits: spec.bits, rate: spec.rate, channels: spec.channels))
            } else {
                try NativeAudioTools.decodeCheck(original)
                try FileManager.default.copyItem(at: original, to: destination)
            }
            guard try signature(original) == before else {
                throw NativeImportError.libraryChanged
            }
            stagedEntries.append((folder: folder, file: destination))
            progress("准备同规格导入副本 \(index + 1) / \(assessment.ready.count)")
            } catch {
                // Remove only this task's failed local copy, so the CLI cannot scan it.
                try FileManager.default.removeItem(at: folder)
                if let position = assessment.items.firstIndex(where: { $0.id == item.id }) {
                    assessment.items[position] = NativeAudioItem(url: item.url, sourceRoot: item.sourceRoot, signature: item.signature,
                        spec: item.spec, disposition: .unresolved, reason: error.localizedDescription, target: nil)
                }
            }
        }
        let config = workspace.appendingPathComponent("config.toml")
        try Self.configuration(source: source).write(to: config, atomically: true, encoding: .utf8)
        let (activeDevice, sysInfoRepaired) = try ensureSysInfoForEngine(
            engine: engine, config: config, device: device, workspace: workspace, progress: progress
        )
        let stamps = try databaseSnapshot(activeDevice)
        progress("正在读取原生数据库并生成导入预览")
        var summary = NativePlanSummary(additions: 0, existing: 0, conversions: 0)
        var skippedExisting = 0
        var skippedExistingTracks: [String] = []
        var remainingStagedCount = stagedEntries.count
        if !stagedEntries.isEmpty {
            let preview = try run(engine, arguments: Self.arguments(config: config, device: activeDevice, dryRun: true), timeout: 1800, device: activeDevice)
            guard preview.status == 0 else {
                let errText = (String(data: preview.stderr, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let outText = (String(data: preview.data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let combined = errText.isEmpty ? outText : "\(errText)\n\(outText)"
                if let friendly = Self.friendlyEngineError(from: combined) {
                    throw NativeImportError.invalidPlanDetail(friendly)
                }
                let snippet = String((errText.isEmpty ? outText : errText).prefix(220))
                if snippet.isEmpty {
                    throw NativeImportError.invalidPlanDetail("原生导入引擎预检退出异常（代码 \(preview.status)），已停止写入。")
                }
                throw NativeImportError.invalidPlanDetail("原生导入引擎预检未通过（代码 \(preview.status)）：\(snippet)")
            }
            // podkit 0.6.0 has --skip-upgrades but no --skip-updates/--add-only flag:
            // when a local track matches an existing track on the iPod with any metadata
            // difference (e.g. genre/year/artwork), podkit plans update-metadata instead of
            // skipping it. In additive-only mode, exclude those already-on-device staged copies
            // and re-verify a strictly copy-only plan so new tracks import without modifying old ones.
            if let updateLabels = Self.extractExistingMetadataUpdateLabels(preview.data), !updateLabels.isEmpty {
                let deviceTrackKeys = readExistingTrackKeys(engine: engine, config: config, device: activeDevice)
                var removedFolders: [URL] = []
                for entry in stagedEntries {
                    let tags = Self.readTrackTags(entry.file)
                    let label = Self.normalizedMatchKey(tags.artist.isEmpty ? tags.title : "\(tags.artist) - \(tags.title)")
                    let titleOnly = Self.normalizedMatchKey(tags.title)
                    let matchesUpdateOp = (!label.isEmpty && updateLabels.contains(label))
                        || (!titleOnly.isEmpty && updateLabels.contains(titleOnly))
                    guard matchesUpdateOp else { continue }
                    if !deviceTrackKeys.isEmpty {
                        let pairKey = Self.normalizedMatchKey("\(tags.artist)|\(tags.title)")
                        let titleKey = Self.normalizedMatchKey("|\(tags.title)")
                        guard deviceTrackKeys.contains(pairKey) || deviceTrackKeys.contains(titleKey) else { continue }
                    }
                    removedFolders.append(entry.folder)
                    let display = tags.artist.isEmpty ? tags.title : "\(tags.artist) - \(tags.title)"
                    skippedExistingTracks.append(display.isEmpty ? entry.file.deletingPathExtension().lastPathComponent : display)
                }
                if !removedFolders.isEmpty {
                    for folder in removedFolders {
                        try? FileManager.default.removeItem(at: folder)
                    }
                    skippedExisting = removedFolders.count
                    remainingStagedCount = stagedEntries.count - skippedExisting
                    if remainingStagedCount == 0 {
                        summary = NativePlanSummary(additions: 0, existing: skippedExisting, conversions: 0)
                    } else {
                        progress("已跳过 \(skippedExisting) 首设备已有曲目，正在重新确认纯新增计划")
                        let retry = try run(engine, arguments: Self.arguments(config: config, device: activeDevice, dryRun: true), timeout: 1800, device: activeDevice)
                        guard retry.status == 0 else {
                            let errText = (String(data: retry.stderr, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let outText = (String(data: retry.data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let combined = errText.isEmpty ? outText : "\(errText)\n\(outText)"
                            if let friendly = Self.friendlyEngineError(from: combined) {
                                throw NativeImportError.invalidPlanDetail(friendly)
                            }
                            let snippet = String((errText.isEmpty ? outText : errText).prefix(220))
                            throw NativeImportError.invalidPlanDetail("跳过已有曲目后二次预检失败（代码 \(retry.status)）：\(snippet)")
                        }
                        let retrySummary = try Self.parsePlan(retry.data, sourceCount: remainingStagedCount)
                        summary = NativePlanSummary(
                            additions: retrySummary.additions,
                            existing: retrySummary.existing + skippedExisting,
                            conversions: retrySummary.conversions
                        )
                    }
                } else {
                    summary = try Self.parsePlan(preview.data, sourceCount: stagedEntries.count)
                }
            } else {
                summary = try Self.parsePlan(preview.data, sourceCount: stagedEntries.count)
            }
        }
        try validate(activeDevice)
        guard try databaseSnapshot(activeDevice) == stamps else { throw NativeImportError.libraryChanged }
        return NativeImportPlan(id: id, device: activeDevice, engine: engine, workspace: workspace,
                                sourceCount: assessment.ready.count, missing: missing, summary: summary,
                                databaseFiles: stamps, stagedFiles: try snapshot(source), assessment: assessment, playlist: playlist,
                                stagedCount: remainingStagedCount, skippedExisting: skippedExisting,
                                skippedExistingTracks: skippedExistingTracks, sysInfoRepaired: sysInfoRepaired)
    }

    func execute(_ plan: NativeImportPlan, progress: @Sendable (String) -> Void) throws -> NativeImportResult {
        try validate(plan.device)
        guard try databaseSnapshot(plan.device) == plan.databaseFiles,
              try snapshot(plan.workspace.appendingPathComponent("music")) == plan.stagedFiles else {
            throw NativeImportError.libraryChanged
        }
        if plan.summary.additions == 0 {
            return try finishPlaylist(plan, completed: 0, backedUp: false, progress: progress)
        }
        let version = try run(plan.engine, arguments: ["--version"], timeout: 15)
        guard version.status == 0,
              String(data: version.data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == Self.engineVersion else {
            throw NativeImportError.incompatibleEngine
        }
        let config = plan.workspace.appendingPathComponent("config.toml")
        // Recreate our isolated config rather than trusting a file edited after preview.
        try Self.configuration(source: plan.workspace.appendingPathComponent("music"))
            .write(to: config, atomically: true, encoding: .utf8)
        progress("正在重新确认导入计划")
        let preview = try run(plan.engine, arguments: Self.arguments(config: config, device: plan.device, dryRun: true), timeout: 1800, device: plan.device)
        let expectedStagedCount = plan.stagedCount ?? plan.sourceCount
        let expectedEngineSummary = NativePlanSummary(
            additions: plan.summary.additions,
            existing: max(0, plan.summary.existing - plan.skippedExisting),
            conversions: plan.summary.conversions
        )
        guard preview.status == 0,
              try Self.parsePlan(preview.data, sourceCount: expectedStagedCount) == expectedEngineSummary else {
            throw NativeImportError.libraryChanged
        }
        let beforeCount = try readTrackCount(plan)
        try validate(plan.device)
        guard try databaseSnapshot(plan.device) == plan.databaseFiles else { throw NativeImportError.libraryChanged }
        progress("正在备份原生数据库与封面索引")
        try backup(plan)
        try validate(plan.device)
        guard try databaseSnapshot(plan.device) == plan.databaseFiles else { throw NativeImportError.libraryChanged }
        progress("正在复制兼容歌曲与封面、写入原生数据库，请保持连接")
        let output = try run(plan.engine, arguments: Self.arguments(config: config, device: plan.device, dryRun: false), timeout: 7200, device: plan.device)
        try validate(plan.device)
        let completed = try Self.parseResult(output.data, exitStatus: output.status)
        guard completed == plan.summary.additions else { throw NativeImportError.engineFailed }
        progress("正在重新读取原生音乐库")
        guard try readTrackCount(plan) == beforeCount + completed else { throw NativeImportError.engineFailed }
        return try finishPlaylist(plan, completed: completed, backedUp: true, progress: progress)
    }

    private func finishPlaylist(_ plan: NativeImportPlan, completed: Int, backedUp: Bool,
                                progress: @Sendable (String) -> Void) throws -> NativeImportResult {
        guard let selection = plan.playlist else {
            return NativeImportResult(completed: completed, existing: plan.summary.existing, backup: backedUp ? plan.backupURL : nil)
        }
        var library = NativeLibraryService(root: root)
        library.mountValidator = mountValidator
        progress("正在匹配原生播放列表与设备文件")
        let preview = try library.playlist(selection, device: plan.device, save: false)
        var didBackup = backedUp
        if preview.changed {
            try validate(plan.device)
            if !didBackup { try backup(plan); didBackup = true }
            progress("正在更新同名播放列表并保留源歌单顺序")
            let saved = try library.playlist(selection, device: plan.device, save: true)
            guard saved.count == preview.count else { throw NativeImportError.engineFailed }
        }
        progress("已校验 \(preview.files.count) 个设备文件与播放列表；实机播放待确认")
        try validate(plan.device)
        return NativeImportResult(completed: completed, existing: plan.summary.existing,
                                  backup: didBackup ? plan.backupURL : nil, playlistCount: preview.count)
    }

    private func readTrackCount(_ plan: NativeImportPlan) throws -> Int {
        let output = try run(plan.engine, arguments: ["--config", plan.workspace.appendingPathComponent("config.toml").path,
            "--device", plan.device.rootURL.path, "--json", "--no-color", "--no-tips", "device", "music", "--tracks"],
            timeout: 120, device: plan.device)
        guard output.status == 0,
              let tracks = try JSONSerialization.jsonObject(with: output.data) as? [[String: Any]] else {
            throw NativeImportError.engineFailed
        }
        return tracks.count
    }

    /// podkit 0.6.0 (libgpod) only detects iPod generation from iPod_Control/Device/SysInfo.
    /// Finder/iTunes on macOS often creates SysInfoExtended without SysInfo, causing podkit to
    /// report generation="unknown" -> deviceSupportsAlac=false and force lossy AAC transcoding
    /// on every ALAC track. When podkit sees unknown generation on a supported iPod profile,
    /// safely back up any existing SysInfo and write ModelNumStr so podkit direct-copies ALAC
    /// and enables artwork support. Never touches iTunesDB or user audio files.
    private func ensureSysInfoForEngine(
        engine: URL,
        config: URL,
        device: IPodDevice,
        workspace: URL,
        progress: @Sendable (String) -> Void
    ) throws -> (device: IPodDevice, repaired: Bool) {
        guard let profile = device.identity.importProfile, profile.nativeWriterSupported else {
            return (device, false)
        }
        guard let info = try? run(engine, arguments: ["--config", config.path,
            "--device", device.rootURL.path, "--json", "--no-color", "--no-tips", "device", "info"],
            timeout: 30, device: device),
              info.status == 0,
              let json = try? JSONSerialization.jsonObject(with: info.data) as? [String: Any],
              let status = json["status"] as? [String: Any],
              let model = status["model"] as? [String: Any],
              let generation = model["generation"] as? String,
              generation.lowercased() == "unknown" else {
            return (device, false)
        }
        guard let code4 = device.identity.modelCode ?? profile.modelCodes.last else {
            return (device, false)
        }
        let deviceDir = device.rootURL.appendingPathComponent("iPod_Control/Device", isDirectory: true)
        let sysInfoURL = deviceDir.appendingPathComponent("SysInfo")
        try FileManager.default.createDirectory(at: deviceDir, withIntermediateDirectories: true)
        var existingLines: [String] = []
        if FileManager.default.fileExists(atPath: sysInfoURL.path) {
            let backupDir = workspace.appendingPathComponent("sysinfo-backup", isDirectory: true)
            try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
            try? FileManager.default.copyItem(at: sysInfoURL, to: backupDir.appendingPathComponent("SysInfo"))
            if let text = try? String(contentsOf: sysInfoURL, encoding: .utf8) {
                existingLines = text.components(separatedBy: .newlines).filter { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    return !trimmed.isEmpty && !trimmed.lowercased().hasPrefix("modelnumstr:")
                }
            }
        }
        progress("正在按当前机型（\(profile.name)）补齐设备 SysInfo 型号标识")
        existingLines.insert("ModelNumStr: M\(code4)", at: 0)
        let hasFirewireGuid = existingLines.contains { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("firewireguid:") }
        if !hasFirewireGuid {
            var guid: String? = nil
            let extendedURL = deviceDir.appendingPathComponent("SysInfoExtended")
            if let data = try? Data(contentsOf: extendedURL),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let rawGuid = (plist["FireWireGUID"] as? String) ?? (plist["FirewireGuid"] as? String) {
                let cleaned = rawGuid.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
                if cleaned.range(of: "^[A-Fa-f0-9]{16}$", options: .regularExpression) != nil {
                    guid = cleaned
                }
            }
            if guid == nil, let hw = IPodKnowledge.hardwareIdentifier(at: device.rootURL),
               hw.range(of: "^[A-Fa-f0-9]{16}$", options: .regularExpression) != nil {
                guid = hw
            }
            if let guid {
                existingLines.append("FirewireGuid: 0x\(guid)")
            }
        }
        let content = existingLines.joined(separator: "\n") + "\n"
        try content.write(to: sysInfoURL, atomically: true, encoding: .utf8)
        // If no hardware profile was detected prior to writing SysInfo, write the provenance marker
        // so IPodKnowledge does not misclassify our configured ModelNumStr as fresh hardware detection.
        if device.identity.profileID == nil {
            let markerURL = deviceDir.appendingPathComponent("MusicBridgeIdentity.json")
            if !FileManager.default.fileExists(atPath: markerURL.path) {
                let marker: [String: Any] = [
                    "schema": 1,
                    "originalProfileID": NSNull(),
                    "writtenModelCode": code4,
                    "configuredProfileID": profile.id
                ]
                if let markerData = try? JSONSerialization.data(withJSONObject: marker, options: [.prettyPrinted]) {
                    try? markerData.write(to: markerURL, options: .atomic)
                }
            }
        }
        var updated = device
        var refreshedIdentity = IPodKnowledge.read(at: device.rootURL)
        refreshedIdentity.userConfirmedProfileID = device.identity.userConfirmedProfileID
        updated.identity = refreshedIdentity
        return (updated, true)
    }

    private func readExistingTrackKeys(engine: URL, config: URL, device: IPodDevice) -> Set<String> {
        guard let output = try? run(engine, arguments: ["--config", config.path,
            "--device", device.rootURL.path, "--json", "--no-color", "--no-tips", "device", "music", "--tracks"],
            timeout: 120, device: device),
              output.status == 0,
              let tracks = try? JSONSerialization.jsonObject(with: output.data) as? [[String: Any]] else {
            return []
        }
        var keys = Set<String>()
        for track in tracks {
            let title = (track["title"] as? String) ?? ""
            let artist = (track["artist"] as? String) ?? ""
            guard !title.isEmpty else { continue }
            keys.insert(Self.normalizedMatchKey("\(artist)|\(title)"))
            keys.insert(Self.normalizedMatchKey("|\(title)"))
        }
        return keys
    }

    static func normalizedMatchKey(_ value: String) -> String {
        value.precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    static func extractExistingMetadataUpdateLabels(_ data: Data) -> Set<String>? {
        guard let documents = try? jsonDocuments(data), documents.count == 1, let doc = documents.first,
              doc["success"] as? Bool == true, doc["dryRun"] as? Bool == true,
              let plan = doc["plan"] as? [String: Any],
              (doc["errors"] as? [Any] ?? []).isEmpty,
              (plan["tracksToRemove"] as? Int) == 0,
              (plan["tracksToUpgrade"] as? Int) == 0,
              (plan["tracksToTranscode"] as? Int) == 0,
              let update = plan["tracksToUpdate"] as? Int, update > 0,
              let operations = doc["operations"] as? [[String: Any]] else {
            return nil
        }
        let nonCopy = operations.filter { ($0["type"] as? String) != "copy" }
        guard !nonCopy.isEmpty,
              nonCopy.allSatisfy({ op in
                  let type = op["type"] as? String ?? ""
                  return type == "update-metadata" || type == "update-sync-tag"
              }) else {
            return nil
        }
        var labels = Set<String>()
        for op in nonCopy {
            if let track = op["track"] as? String, !track.isEmpty {
                labels.insert(normalizedMatchKey(track))
            }
        }
        return labels.isEmpty ? nil : labels
    }

    private static func readTrackTags(_ url: URL) -> (title: String, artist: String, album: String) {
        let asset = AVURLAsset(url: url)
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var title = ""; var artist = ""; var album = "" }
        let box = Box()
        Task.detached(priority: .utility) {
            if let items = try? await asset.load(.commonMetadata) {
                for item in items {
                    guard let value = try? await item.load(.stringValue), !value.isEmpty else { continue }
                    switch item.commonKey {
                    case .commonKeyTitle?: if box.title.isEmpty { box.title = value }
                    case .commonKeyArtist?: if box.artist.isEmpty { box.artist = value }
                    case .commonKeyAlbumName?: if box.album.isEmpty { box.album = value }
                    default: break
                    }
                }
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 5.0)
        if box.title.isEmpty {
            box.title = url.deletingPathExtension().lastPathComponent
        }
        return (box.title, box.artist, box.album)
    }

    private static func formatNonCopyOperationDetails(_ operations: [[String: Any]]) -> String {
        let nonCopy = operations.filter { ($0["type"] as? String) != "copy" }
        guard !nonCopy.isEmpty else { return "" }
        let items = nonCopy.prefix(3).map { op -> String in
            let type = op["type"] as? String ?? "unknown"
            let track = op["track"] as? String ?? "未知曲目"
            if let changes = op["changes"] as? [[String: Any]], !changes.isEmpty {
                let fields = changes.prefix(3).map { change -> String in
                    let field = change["field"] as? String ?? "字段"
                    let fromVal = change["from"].map { "\($0)" } ?? "空"
                    let toVal = change["to"].map { "\($0)" } ?? "空"
                    return "\(field)(\(String(fromVal.prefix(24))) → \(String(toVal.prefix(24))))"
                }.joined(separator: "、")
                return "\(track) [\(type): \(fields)]"
            }
            return "\(track) [\(type)]"
        }
        let suffix = nonCopy.count > 3 ? " 等共 \(nonCopy.count) 首" : ""
        return items.joined(separator: "；") + suffix
    }

    static func parsePlan(_ data: Data, sourceCount: Int) throws -> NativePlanSummary {
        let documents = try jsonDocuments(data)
        guard documents.count == 1, let doc = documents.first,
              doc["success"] as? Bool == true, doc["dryRun"] as? Bool == true,
              let plan = doc["plan"] as? [String: Any],
              let add = plan["tracksToAdd"] as? Int, add >= 0,
              let existing = plan["tracksExisting"] as? Int, existing >= 0,
              let transcode = plan["tracksToTranscode"] as? Int, transcode >= 0,
              let copy = plan["tracksToCopy"] as? Int, copy >= 0 else {
            let raw = String((String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))
            if let friendly = Self.friendlyEngineError(from: raw) {
                throw NativeImportError.invalidPlanDetail(friendly)
            }
            if !raw.isEmpty {
                throw NativeImportError.invalidPlanDetail("导入计划返回格式异常，已停止写入。引擎原文：\(raw)")
            }
            throw NativeImportError.invalidPlan
        }
        let errors = doc["errors"] as? [Any] ?? []
        if !errors.isEmpty {
            let errSummary = errors.prefix(3).map { "\($0)" }.joined(separator: "；")
            throw NativeImportError.invalidPlanDetail("引擎预检报错，已停止写入：\(String(errSummary.prefix(200)))")
        }
        let remove = plan["tracksToRemove"] as? Int ?? -1
        let update = plan["tracksToUpdate"] as? Int ?? -1
        let upgrade = plan["tracksToUpgrade"] as? Int ?? -1
        let operations = doc["operations"] as? [[String: Any]] ?? []
        let stats = "计划统计：新增 \(add) 首、跳过已有 \(existing) 首、修改 \(max(0, update)) 首、移除 \(max(0, remove)) 首、升级 \(max(0, upgrade)) 首"
        let opDetail = formatNonCopyOperationDetails(operations)
        if remove != 0 || update != 0 || upgrade != 0 {
            let detailPart = opDetail.isEmpty ? "" : "；涉及曲目：\(opDetail)"
            throw NativeImportError.invalidPlanDetail("计划包含对设备已有歌曲的修改，已停止写入以保护原有旧歌。\(stats)\(detailPart)。")
        }
        if transcode != 0 || copy != add {
            let detailPart = opDetail.isEmpty ? "" : "；涉及曲目：\(opDetail)"
            throw NativeImportError.invalidPlanDetail("引擎计划对 \(transcode) 首曲目执行转码（复制 \(copy) / 新增 \(add)），已停止写入以保护无损规格。\(stats)\(detailPart)。请确认设备机型支持 ALAC 无损，或先将源文件无损转换为 16bit / 44.1–48kHz ALAC (.m4a) 后重试。")
        }
        if add + existing != sourceCount {
            let warnings = (doc["scanWarnings"] as? [Any] ?? []).prefix(2).map { "\($0)" }.joined(separator: "；")
            let warnPart = warnings.isEmpty ? "" : "；扫描警告：\(String(warnings.prefix(120)))"
            throw NativeImportError.invalidPlanDetail("待导入共 \(sourceCount) 首，但引擎识别合计 \(add + existing) 首（\(stats)）\(warnPart)。")
        }
        guard operations.count == add,
              operations.allSatisfy({ $0["type"] as? String == "copy" }) else {
            let detailPart = opDetail.isEmpty ? "" : "；非复制项：\(opDetail)"
            throw NativeImportError.invalidPlanDetail("导入操作清单与纯新增复制计划不一致，已停止写入。\(stats)\(detailPart)。")
        }
        return NativePlanSummary(additions: add, existing: existing, conversions: transcode)
    }

    static func parseResult(_ data: Data, exitStatus: Int32) throws -> Int {
        let documents = try jsonDocuments(data)
        guard exitStatus == 0, !documents.isEmpty,
              documents.allSatisfy({ $0["success"] as? Bool == true && $0["dryRun"] as? Bool == false
                  && ($0["errors"] as? [Any] ?? []).isEmpty
                  && ($0["executionWarnings"] as? [Any] ?? []).isEmpty }),
              let result = documents.last?["result"] as? [String: Any],
              result["failed"] as? Int == 0, let completed = result["completed"] as? Int, completed >= 0 else {
            throw NativeImportError.engineFailed
        }
        return completed
    }

    /// podkit 0.6 emits consecutive pretty-printed JSON objects, not one JSON array.
    private static func jsonDocuments(_ data: Data) throws -> [[String: Any]] {
        var documents: [[String: Any]] = []
        var depth = 0, start = 0
        var quoted = false, escaped = false
        let bytes = Array(data)
        for (index, byte) in bytes.enumerated() {
            if depth == 0 {
                if [9, 10, 13, 32].contains(byte) { continue }
                guard byte == 123 else { throw NativeImportError.invalidPlan }
                start = index
            }
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
            } else if byte == 34 { quoted = true }
            else if byte == 123 { depth += 1 }
            else if byte == 125 {
                depth -= 1
                if depth == 0 {
                    guard let doc = try JSONSerialization.jsonObject(with: Data(bytes[start...index])) as? [String: Any] else {
                        throw NativeImportError.invalidPlan
                    }
                    documents.append(doc)
                }
            }
        }
        guard depth == 0, !quoted, !documents.isEmpty else { throw NativeImportError.invalidPlan }
        return documents
    }

    private func validateMount(_ device: IPodDevice) throws {
        if let mountValidator { try mountValidator(device); return }
        // Use a fresh URL so cached URL resource values cannot mask a remount.
        let root = URL(fileURLWithPath: device.rootURL.path)
        guard device.hasNativeDatabase, device.canImport, let identity = device.volumeIdentifier,
              let values = try? root.resourceValues(forKeys: [.isVolumeKey, .volumeIsReadOnlyKey, .volumeUUIDStringKey]),
              values.isVolume == true, values.volumeIsReadOnly == false, values.volumeUUIDString == identity else {
            throw NativeImportError.invalidDevice
        }
    }

    private func validate(_ device: IPodDevice) throws {
        try validateMount(device)
        var current = IPodKnowledge.read(at: device.rootURL)
        current.userConfirmedProfileID = device.identity.userConfirmedProfileID
        guard device.identity.permitsNativeImport, current == device.identity else {
            throw NativeAudioError.unknownModel
        }
        let db = device.rootURL.appendingPathComponent("iPod_Control/iTunes/iTunesDB")
        guard db.resolvingSymlinksInPath().path == db.path,
              FileManager.default.isWritableFile(atPath: db.path) else { throw NativeImportError.invalidDevice }
        let handle = try FileHandle(forReadingFrom: db)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 4) == Data("mhbd".utf8) else { throw NativeImportError.invalidDevice }
    }

    private func signature(_ file: URL) throws -> FileSignature {
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = values.fileSize, let date = values.contentModificationDate else { throw NativeImportError.backupFailed }
        return FileSignature(size: UInt64(size), modificationDate: date)
    }

    private func snapshot(_ directory: URL) throws -> [String: FileSignature] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return [:] }
        guard directory.resolvingSymlinksInPath().path == directory.path else { throw NativeImportError.backupFailed }
        var result: [String: FileSignature] = [:]
        // contentsOfDirectory throws on unreadable subdirectories instead of silently
        // accepting a partial backup from FileManager's recursive enumerator.
        for file in try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]) {
            guard file.resolvingSymlinksInPath().path == file.path else { throw NativeImportError.backupFailed }
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            if values.isRegularFile == true {
                result[file.lastPathComponent] = try signature(file)
            } else if values.isDirectory == true {
                for (path, stamp) in try snapshot(file) { result[file.lastPathComponent + "/" + path] = stamp }
            } else {
                throw NativeImportError.backupFailed
            }
        }
        return result
    }

    private func databaseSnapshot(_ device: IPodDevice) throws -> [String: FileSignature] {
        var result: [String: FileSignature] = [:]
        for name in ["iTunes", "Artwork", "Device"] {
            for (path, stamp) in try snapshot(device.rootURL.appendingPathComponent("iPod_Control/" + name)) {
                result[name + "/" + path] = stamp
            }
        }
        guard result["iTunes/iTunesDB"] != nil else { throw NativeImportError.invalidDevice }
        return result
    }

    private func backup(_ plan: NativeImportPlan) throws {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: plan.backupURL.path) else { throw NativeImportError.backupFailed }
        for (path, stamp) in plan.databaseFiles {
            try validate(plan.device)
            let original = plan.device.rootURL.appendingPathComponent("iPod_Control/" + path)
            let destination = plan.backupURL.appendingPathComponent(path)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try manager.copyItem(at: original, to: destination)
            guard try signature(destination).size == stamp.size, try signature(original) == stamp else {
                throw NativeImportError.backupFailed
            }
        }
    }

    private func run(_ executable: URL, arguments: [String], timeout: TimeInterval,
                     device: IPodDevice? = nil) throws -> (status: Int32, data: Data, stderr: Data) {
        let process = Process()
        process.executableURL = executable; process.arguments = arguments
        // Ignore the user's podkit env/config and close stdin; never answer prompts automatically.
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("PODKIT_") }
        environment["PATH"] = Self.engineEnvironmentPATH()
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("musicbridge-native-\(UUID()).json")
        let errFile = FileManager.default.temporaryDirectory.appendingPathComponent("musicbridge-native-err-\(UUID()).txt")
        FileManager.default.createFile(atPath: output.path, contents: nil)
        FileManager.default.createFile(atPath: errFile.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.removeItem(at: errFile)
        }
        let handle = try FileHandle(forWritingTo: output)
        let errHandle = try FileHandle(forWritingTo: errFile)
        defer {
            try? handle.close()
            try? errHandle.close()
        }
        process.standardOutput = handle
        process.standardError = errHandle
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            // The database can legitimately be in the middle of a write here.
            // Only monitor the mount identity until the process finishes.
            let deviceChanged = device.map { (try? validateMount($0)) == nil } ?? false
            if Task.isCancelled || Date() > deadline || deviceChanged {
                process.terminate()
                // Give the engine time to save its interrupted database, then bound the wait.
                let grace = Date().addingTimeInterval(10)
                while process.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.1) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                process.waitUntilExit()
                throw NativeImportError.engineFailed
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        process.waitUntilExit()
        guard try signature(output).size < 32 * 1024 * 1024 else { throw NativeImportError.invalidPlan }
        let stderrData = (try? Data(contentsOf: errFile)) ?? Data()
        return (process.terminationStatus, try Data(contentsOf: output), stderrData)
    }
}
