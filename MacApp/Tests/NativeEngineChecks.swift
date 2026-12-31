import Foundation

enum NativeEngineChecks {
    static func run() throws {
        // Regression check: release builds lack a source checkout's script/native_library.cjs
        // and must fall back to Bundle.main Resources (and then Application Support).
        do {
            let fm = FileManager.default
            let tempRoot = fm.temporaryDirectory.appendingPathComponent("NativeHelperResolve-\(UUID())", isDirectory: true)
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempRoot) }

            let fakeRoot = tempRoot.appendingPathComponent("home-root", isDirectory: true)
            let fakeBundleRes = tempRoot.appendingPathComponent("App.app/Contents/Resources/native_library.cjs")
            let fakeAppSupport = tempRoot.appendingPathComponent("ApplicationSupport", isDirectory: true)
            let fakeAppSupportHelper = fakeAppSupport.appendingPathComponent("MusicBridge/script/native_library.cjs")
            let fakeRootHelper = fakeRoot.appendingPathComponent("script/native_library.cjs")

            try fm.createDirectory(at: fakeRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: fakeBundleRes.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: fakeAppSupportHelper.deletingLastPathComponent(), withIntermediateDirectories: true)

            precondition(NativeLibraryService.resolveHelperURL(
                root: fakeRoot, bundleResourceURL: fakeBundleRes, appSupportDirectory: fakeAppSupport) == nil)

            try Data("app-support".utf8).write(to: fakeAppSupportHelper)
            precondition(NativeLibraryService.resolveHelperURL(
                root: fakeRoot, bundleResourceURL: fakeBundleRes, appSupportDirectory: fakeAppSupport) == fakeAppSupportHelper)

            try Data("bundle".utf8).write(to: fakeBundleRes)
            precondition(NativeLibraryService.resolveHelperURL(
                root: fakeRoot, bundleResourceURL: fakeBundleRes, appSupportDirectory: fakeAppSupport) == fakeBundleRes)

            try fm.createDirectory(at: fakeRootHelper.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("root".utf8).write(to: fakeRootHelper)
            precondition(NativeLibraryService.resolveHelperURL(
                root: fakeRoot, bundleResourceURL: fakeBundleRes, appSupportDirectory: fakeAppSupport) == fakeRootHelper)
            print("PASS: native_library.cjs helper fallback resolution (root -> bundle -> Application Support)")
        }

        // Regression check: components-6 installs podkit under Application Support/MusicBridge/work/native-tools/podkit-0.6.0/podkit,
        // NOT under the user's download directory (root). NativeIPodImporter must find podkit in Application Support first.
        do {
            let fm = FileManager.default
            let tempRoot = fm.temporaryDirectory.appendingPathComponent("PodkitResolve-\(UUID())", isDirectory: true)
            try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: tempRoot) }

            let fakeRoot = tempRoot.appendingPathComponent("user-music-root", isDirectory: true)
            let fakeAppSupport = tempRoot.appendingPathComponent("ApplicationSupport", isDirectory: true)
            let fakeBundleResDir = tempRoot.appendingPathComponent("App.app/Contents/Resources", isDirectory: true)
            let fakeBundlePodkit = fakeBundleResDir.appendingPathComponent("podkit")
            let appSupportPodkit = fakeAppSupport.appendingPathComponent("MusicBridge/work/native-tools/podkit-0.6.0/podkit")
            let rootPodkit = fakeRoot.appendingPathComponent("work/native-tools/podkit-0.6.0/podkit")

            try fm.createDirectory(at: fakeRoot, withIntermediateDirectories: true)
            try fm.createDirectory(at: fakeBundleResDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: appSupportPodkit.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createDirectory(at: rootPodkit.deletingLastPathComponent(), withIntermediateDirectories: true)

            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: rootPodkit)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rootPodkit.path)
            precondition(NativeIPodImporter.resolveEngineURL(
                root: fakeRoot, appSupportDirectory: fakeAppSupport, bundleResourceURL: fakeBundleResDir) == rootPodkit)

            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeBundlePodkit)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeBundlePodkit.path)
            precondition(NativeIPodImporter.resolveEngineURL(
                root: fakeRoot, appSupportDirectory: fakeAppSupport, bundleResourceURL: fakeBundlePodkit) == fakeBundlePodkit)

            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: appSupportPodkit)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: appSupportPodkit.path)
            precondition(NativeIPodImporter.resolveEngineURL(
                root: fakeRoot, appSupportDirectory: fakeAppSupport, bundleResourceURL: fakeBundlePodkit) == appSupportPodkit)
            print("PASS: podkit engine resolution (Application Support -> Bundle -> root)")
        }

        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let engine = NativeIPodImporter(root: repo).engineURL() else {
            print("SKIP: real podkit contract checks (engine not installed)")
            return
        }
        let manager = FileManager.default
        // Keep this isolated fixture beneath work/ to avoid macOS /var ->
        // /private/var URL aliasing in the production symlink protection checks.
        let base = repo.appendingPathComponent("work/native-engine-checks/\(UUID())")
        defer { try? manager.removeItem(at: base) }
        let volume = base.appendingPathComponent("synthetic-device")
        let info = volume.appendingPathComponent("iPod_Control/Device")
        let source = base.appendingPathComponent("music 含空格")
        let stage = base.appendingPathComponent("strict-import")
        try manager.createDirectory(at: info, withIntermediateDirectories: true)
        try manager.createDirectory(at: source, withIntermediateDirectories: true)
        try manager.createDirectory(at: stage, withIntermediateDirectories: true)
        // Synthetic Video-model fixture. This is an ordinary temporary directory,
        // never a connected iPod or a mounted user volume.
        try "ModelNumStr: MA002\nFirewireGuid: 0x000A27001A2B3C4D\n".write(to: info.appendingPathComponent("SysInfo"), atomically: true, encoding: .utf8)
        let config = base.appendingPathComponent("config.toml")
        try NativeIPodImporter.configuration(source: stage).write(to: config, atomically: true, encoding: .utf8)
        var fixture = IPodDevice(name: "Synthetic", rootURL: volume, musicURL: volume.appendingPathComponent("Music"),
                                 writeState: .writable, isRockbox: false, hasNativeDatabase: true, identity: IPodKnowledge.read(at: volume))
        func invoke(_ binary: URL, _ args: [String]) throws -> (Int32, Data) {
            let task = Process(); task.executableURL = binary; task.arguments = args
            task.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("PODKIT_") }
            task.standardInput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            let pipe = Pipe(); task.standardOutput = pipe
            try task.run()
            let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45, execute: timeout)
            defer { timeout.cancel() }
            let output = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
            return (task.terminationStatus, output)
        }
        let version = try invoke(engine, ["--version"])
        precondition(version.0 == 0 && String(data: version.1, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "0.6.0")
        let common = ["--config", config.path, "--device", volume.path, "--json", "--no-color", "--no-tips"]
        let initialized = try invoke(engine, common + ["device", "init"])
        precondition(initialized.0 == 0)
        let ffmpegBinary = try NativeAudioTools.tool("ffmpeg")
        for (file, codec, title) in [("copy.mp3", "libmp3lame", "直接复制"), ("convert.flac", "flac", "需要转码")] {
            let generated = try invoke(ffmpegBinary,
                ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=44100", "-t", "0.1", "-ac", "2", "-c:a", codec,
                 "-metadata", "title=\(title)", "-metadata", "artist=测试歌手", "-metadata", "album=保留原专辑", source.appendingPathComponent(file).path])
            precondition(generated.0 == 0)
        }
        let originals = try ["copy.mp3", "convert.flac"].map { try Data(contentsOf: source.appendingPathComponent($0)) }
        let assessed = try NativeAudioPlanner().assess(["copy.mp3", "convert.flac"].map { (source.appendingPathComponent($0), source) }, device: fixture) { _ in }
        precondition(assessed.ready.count == 2 && assessed.sameSpecCount == 1 && assessed.lossyCount == 1)
        try manager.copyItem(at: source.appendingPathComponent("copy.mp3"), to: stage.appendingPathComponent("copy.mp3"))
        let lossless = assessed.ready.first { $0.disposition == .sameSpecALAC }!
        let target = NativeAudioSpec(codec: "alac", bits: 16, rate: 44100, channels: 2)
        _ = try NativeAudioTools.convert(lossless, to: stage.appendingPathComponent("lossless.m4a"), target: target)
        func pcm(_ url: URL) throws -> Data {
            let result = try invoke(ffmpegBinary, ["-nostdin", "-v", "error", "-i", url.path, "-map", "0:a:0", "-f", "s16le", "-"])
            precondition(result.0 == 0); return result.1
        }
        let sourcePCM = try pcm(lossless.url), outputPCM = try pcm(stage.appendingPathComponent("lossless.m4a"))
        precondition(sourcePCM == outputPCM)
        let hires = source.appendingPathComponent("hires.flac")
        let generated = try invoke(ffmpegBinary, ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=96000", "-t", "0.1", "-ac", "2", "-c:a", "flac", "-sample_fmt", "s32", hires.path])
        precondition(generated.0 == 0)
        let highAssessment = try NativeAudioPlanner().assess([(hires, source)], device: fixture) { _ in }
        precondition(highAssessment.ready.isEmpty && highAssessment.pending.count == 1)
        let high = highAssessment.pending[0]
        _ = try NativeAudioTools.convert(high, to: base.appendingPathComponent("converted/high.m4a"), target: high.target!)
        let convertedSpec = try NativeAudioTools.probe(base.appendingPathComponent("converted/high.m4a"))
        precondition(convertedSpec == target)
        // Verify zero-Homebrew AudioToolbox nativeProbe matches ffprobe on MP3, FLAC, and ALAC (.m4a):
        let mp3Native = try NativeAudioTools.nativeProbe(source.appendingPathComponent("copy.mp3"))
        let flacNative = try NativeAudioTools.nativeProbe(source.appendingPathComponent("convert.flac"))
        let alacNative = try NativeAudioTools.nativeProbe(base.appendingPathComponent("converted/high.m4a"))
        precondition(mp3Native == NativeAudioSpec(codec: "mp3", bits: nil, rate: 44100, channels: 2))
        precondition(flacNative.codec == "flac")
        precondition(alacNative == target)
        print("PASS: zero-Homebrew AudioToolbox nativeProbe matches MP3 / FLAC / ALAC specifications")
        let db = volume.appendingPathComponent("iPod_Control/iTunes/iTunesDB")
        let initialDatabase = try Data(contentsOf: db)
        let preview = try invoke(engine, NativeIPodImporter.arguments(config: config, device: fixture, dryRun: true))
        precondition(preview.0 == 0)
        let plan = try NativeIPodImporter.parsePlan(preview.1, sourceCount: 2)
        precondition(plan.additions == 2 && plan.conversions == 0)
        let afterPreview = try Data(contentsOf: db)
        precondition(initialDatabase == afterPreview)
        let written = try invoke(engine, NativeIPodImporter.arguments(config: config, device: fixture, dryRun: false))
        let completed = try NativeIPodImporter.parseResult(written.1, exitStatus: written.0)
        precondition(completed == 2)
        let readback = try invoke(engine, common + ["device", "music", "--tracks"])
        let tracks = try JSONSerialization.jsonObject(with: readback.1) as! [[String: Any]]
        precondition(readback.0 == 0 && tracks.count == 2)
        precondition(tracks.allSatisfy { $0["album"] as? String == "保留原专辑" && $0["hasFile"] as? Bool == true })
        let repeated = try invoke(engine, NativeIPodImporter.arguments(config: config, device: fixture, dryRun: true))
        let repeatPlan = try NativeIPodImporter.parsePlan(repeated.1, sourceCount: 2)
        precondition(repeated.0 == 0 && repeatPlan.additions == 0 && repeatPlan.existing == 2)
        let finalOriginals = try ["copy.mp3", "convert.flac"].map { try Data(contentsOf: source.appendingPathComponent($0)) }
        precondition(originals == finalOriginals)
        let service = NativeIPodImporter(root: repo, mountValidator: { device in
            guard device.rootURL == volume else { throw NativeImportError.invalidDevice }
        })
        // libgpod initialization may normalize device metadata. Use the identity
        // observed after fixture initialization, as the actual mount scanner does.
        fixture.identity = IPodKnowledge.read(at: volume)
        precondition(fixture.identity.permitsNativeImport)
        let firstPlan = try service.prepare(files: ["copy.mp3", "convert.flac", "hires.flac"].map { (source.appendingPathComponent($0), source) },
            device: fixture, missing: 0) { _ in }
        defer { try? manager.removeItem(at: firstPlan.workspace) }
        precondition(firstPlan.sourceCount == 2 && firstPlan.assessment?.pending.count == 1)
        let firstResult = try service.execute(firstPlan) { _ in }
        precondition(firstResult.completed == 0 && firstResult.existing == 2 && firstResult.backup == nil)
        let playlist = PlaylistSelection(id: "synthetic", name: "测试歌单", sourceURL: URL(string: "https://example.invalid/playlist")!,
            coverURL: URL(string: "https://example.invalid/cover.jpg")!, tracks: [
                .init(title: "需要转码", artist: "测试歌手"), .init(title: "直接复制", artist: "测试歌手")], sourceTrackCount: 2)
        let playlistPlan = try service.prepare(files: ["copy.mp3", "convert.flac"].map { (source.appendingPathComponent($0), source) },
            device: fixture, missing: 0, playlist: playlist) { _ in }
        defer { try? manager.removeItem(at: playlistPlan.workspace) }
        let playlistResult = try service.execute(playlistPlan) { _ in }
        precondition(playlistResult.completed == 0 && playlistResult.playlistCount == 2 && playlistResult.backup != nil)
        let library = NativeLibraryService(root: repo, mountValidator: { device in
            guard device.rootURL == volume else { throw NativeImportError.invalidDevice }
        })
        let inspected = try library.playlist(playlist, device: fixture, save: false)
        precondition(!inspected.changed && inspected.count == 2 && inspected.files.count == 2)
        precondition(inspected.titles == ["需要转码", "直接复制"])
        let beforeConflict = try Data(contentsOf: db)
        var conflicting = playlist; conflicting.tracks.removeLast()
        do { _ = try library.playlist(conflicting, device: fixture, save: true); preconditionFailure("Unrelated membership must not be replaced") }
        catch { let after = try Data(contentsOf: db); precondition(after == beforeConflict) }
        let repeatedPlaylistPlan = try service.prepare(files: ["copy.mp3", "convert.flac"].map { (source.appendingPathComponent($0), source) },
            device: fixture, missing: 0, playlist: playlist) { _ in }
        defer { try? manager.removeItem(at: repeatedPlaylistPlan.workspace) }
        let repeatedPlaylist = try service.execute(repeatedPlaylistPlan) { _ in }
        precondition(repeatedPlaylist.backup == nil && repeatedPlaylist.completed == 0 && repeatedPlaylist.playlistCount == 2)
        let afterRepeatedPlaylist = try Data(contentsOf: db)
        precondition(afterRepeatedPlaylist == beforeConflict)
        try NativeWorkflowChecks.run(repo: repo, base: base)
        let conversionPlan = try service.prepare(files: [(base.appendingPathComponent("converted/high.m4a"), base)], device: fixture, missing: 0) { _ in }
        defer { try? manager.removeItem(at: conversionPlan.workspace) }
        let convertedResult = try service.execute(conversionPlan) { _ in }
        precondition(convertedResult.completed == 1 && convertedResult.backup != nil)
        precondition(manager.fileExists(atPath: conversionPlan.backupURL.appendingPathComponent("iTunes/iTunesDB").path))
        let afterSecondStage = try invoke(engine, common + ["device", "music", "--tracks"])
        let allTracks = try JSONSerialization.jsonObject(with: afterSecondStage.1) as! [[String: Any]]
        precondition(afterSecondStage.0 == 0 && allTracks.count == 3)

        // v9.7 regression: near-empty iPod + incremental dedup when an existing track on iPod
        // has a metadata difference (e.g. genre) alongside a brand-new track. podkit plans
        // update-metadata for the existing track; NativeIPodImporter must skip the existing track
        // without modifying it on the iPod and cleanly import the new track.
        let incrementalDir = base.appendingPathComponent("incremental-dedup")
        try manager.createDirectory(at: incrementalDir, withIntermediateDirectories: true)
        let existingWithDiffMeta = incrementalDir.appendingPathComponent("existing-diff.mp3")
        let brandNewTrack = incrementalDir.appendingPathComponent("brand-new.m4a")
        let genExisting = try invoke(ffmpegBinary,
            ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=997:sample_rate=44100", "-t", "0.1", "-ac", "2", "-c:a", "libmp3lame",
             "-metadata", "title=直接复制", "-metadata", "artist=测试歌手", "-metadata", "album=保留原专辑", "-metadata", "genre=Mandopop",
             existingWithDiffMeta.path])
        precondition(genExisting.0 == 0)
        let genNew = try invoke(ffmpegBinary,
            ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=523:sample_rate=44100", "-t", "0.1", "-ac", "2", "-c:a", "alac",
             "-metadata", "title=全新单曲", "-metadata", "artist=新歌手", "-metadata", "album=新专辑",
             brandNewTrack.path])
        precondition(genNew.0 == 0)
        let incrementalPlan = try service.prepare(
            files: [(existingWithDiffMeta, incrementalDir), (brandNewTrack, incrementalDir)],
            device: fixture, missing: 0) { _ in }
        defer { try? manager.removeItem(at: incrementalPlan.workspace) }
        precondition(incrementalPlan.summary.additions == 1 && incrementalPlan.summary.existing == 1 && incrementalPlan.skippedExisting == 1)
        let incrementalResult = try service.execute(incrementalPlan) { _ in }
        precondition(incrementalResult.completed == 1 && incrementalResult.existing == 1 && incrementalResult.backup != nil)
        let afterIncremental = try invoke(engine, common + ["device", "music", "--tracks"])
        let finalTracks = try JSONSerialization.jsonObject(with: afterIncremental.1) as! [[String: Any]]
        precondition(afterIncremental.0 == 0 && finalTracks.count == 4)
        let untouchedExisting = finalTracks.first { ($0["title"] as? String) == "直接复制" }
        precondition(untouchedExisting != nil && (untouchedExisting?["genre"] as? String) == nil)
        print("PASS: incremental dedup skips existing track with metadata diff without modifying iPod database and adds new tracks")

        // v9.8 regression: 3 folder scenarios (FLAC folder on SysInfo-less Classic 3G, 96kHz ALAC folder, normal 44.1kHz ALAC folder)
        let classicVol = base.appendingPathComponent("classic3g-nosysinfo")
        try manager.createDirectory(at: classicVol.appendingPathComponent("iPod_Control/Device"), withIntermediateDirectories: true)
        let classicInitCfg = base.appendingPathComponent("classic-init.toml")
        try NativeIPodImporter.configuration(source: stage).write(to: classicInitCfg, atomically: true, encoding: .utf8)
        let classicInit = try invoke(engine, ["--config", classicInitCfg.path, "--device", classicVol.path, "--json", "--no-color", "--no-tips", "device", "init"])
        precondition(classicInit.0 == 0)
        // Deliberately remove SysInfo and place only SysInfoExtended (with FireWireGUID),
        // reproducing a macOS Finder-restored Classic 3G where podkit reports generation="unknown":
        try? manager.removeItem(at: classicVol.appendingPathComponent("iPod_Control/Device/SysInfo"))
        let extendedPlist: [String: Any] = ["FireWireGUID": "000A27001A2B3C4D"]
        let extendedData = try PropertyListSerialization.data(fromPropertyList: extendedPlist, format: .xml, options: 0)
        try extendedData.write(to: classicVol.appendingPathComponent("iPod_Control/Device/SysInfoExtended"))
        var classicFixture = IPodDevice(name: "Classic3G", rootURL: classicVol, musicURL: classicVol.appendingPathComponent("Music"),
                                        writeState: .writable, isRockbox: false, hasNativeDatabase: true,
                                        identity: IPodKnowledge.read(at: classicVol))
        let classicService = NativeIPodImporter(root: repo, mountValidator: { device in
            guard device.rootURL == classicVol else { throw NativeImportError.invalidDevice }
        })
        let classicProfile = classicFixture.identity.importProfile!

        // Scenario 1: FLAC 16bit/44.1kHz folder on SysInfo-less iPod classic 3G
        let flacFolder = base.appendingPathComponent("folder-flac")
        try manager.createDirectory(at: flacFolder, withIntermediateDirectories: true)
        let flacFile = flacFolder.appendingPathComponent("时间的味道.flac")
        let genFlac = try invoke(ffmpegBinary,
            ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "anoisesrc=c=pink:r=44100:d=0.2", "-ac", "2", "-c:a", "flac", "-sample_fmt", "s16",
             "-metadata", "title=时间的味道", "-metadata", "artist=林志炫", "-metadata", "album=测试专辑", flacFile.path])
        precondition(genFlac.0 == 0)
        let flacBefore = try Data(contentsOf: flacFile)
        let flacPreflight = BridgeModel.preflightFolderFormats([flacFile], profile: classicProfile)
        precondition(flacPreflight?.sameSpecConvertCount == 1 && flacPreflight?.directCount == 0 && flacPreflight?.unsupportedCount == 0)
        let flacPlan = try classicService.prepare(files: [(flacFile, flacFolder)], device: classicFixture, missing: 0) { _ in }
        defer { try? manager.removeItem(at: flacPlan.workspace) }
        precondition(flacPlan.sysInfoRepaired == true && flacPlan.summary == NativePlanSummary(additions: 1, existing: 0, conversions: 0))
        let flacResult = try classicService.execute(flacPlan) { _ in }
        precondition(flacResult.completed == 1 && flacResult.backup != nil)
        let flacAfter = try Data(contentsOf: flacFile)
        precondition(flacAfter == flacBefore)
        // Refresh fixture identity after SysInfo repair (just like BridgeModel.refreshDevice())
        classicFixture.identity = IPodKnowledge.read(at: classicVol)

        // Scenario 2: 96kHz / 24bit ALAC folder -> deferred to ALAC 16bit / 48kHz, then converted & imported copy-only
        let hiresFolder = base.appendingPathComponent("folder-96k-alac")
        try manager.createDirectory(at: hiresFolder, withIntermediateDirectories: true)
        let hiresAlac = hiresFolder.appendingPathComponent("如果不是因为你.m4a")
        let genHiresAlac = try invoke(ffmpegBinary,
            ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=96000", "-t", "0.2", "-ac", "2", "-c:a", "alac", "-sample_fmt", "s32p",
             "-metadata", "title=如果不是因为你", "-metadata", "artist=林志炫", "-metadata", "album=测试专辑", hiresAlac.path])
        precondition(genHiresAlac.0 == 0)
        let hiresBefore = try Data(contentsOf: hiresAlac)
        let hiresPreflight = BridgeModel.preflightFolderFormats([hiresAlac], profile: classicProfile)
        precondition(hiresPreflight?.highResDeferredCount == 1 && hiresPreflight?.directCount == 0)
        let hiresAssess = try NativeAudioPlanner().assess([(hiresAlac, hiresFolder)], device: classicFixture) { _ in }
        precondition(hiresAssess.ready.isEmpty && hiresAssess.pending.count == 1 && hiresAssess.pending[0].target == NativeAudioSpec(codec: "alac", bits: 16, rate: 48000, channels: 2))
        let hiresConverted = base.appendingPathComponent("folder-96k-converted/如果不是因为你.m4a")
        _ = try NativeAudioTools.convert(hiresAssess.pending[0], to: hiresConverted, target: hiresAssess.pending[0].target!)
        let hiresPlan = try classicService.prepare(files: [(hiresConverted, hiresConverted.deletingLastPathComponent())], device: classicFixture, missing: 0) { _ in }
        defer { try? manager.removeItem(at: hiresPlan.workspace) }
        precondition(hiresPlan.summary == NativePlanSummary(additions: 1, existing: 0, conversions: 0))
        let hiresResult = try classicService.execute(hiresPlan) { _ in }
        let hiresAfter = try Data(contentsOf: hiresAlac)
        precondition(hiresResult.completed == 1 && hiresAfter == hiresBefore)

        // Scenario 3: Normal 44.1kHz / 16bit ALAC folder -> direct copy-only, zero conversion
        let alac44Folder = base.appendingPathComponent("folder-44k-alac")
        try manager.createDirectory(at: alac44Folder, withIntermediateDirectories: true)
        let alac44File = alac44Folder.appendingPathComponent("只为你唱.m4a")
        let genAlac44 = try invoke(ffmpegBinary,
            ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "anoisesrc=c=pink:r=44100:d=0.2", "-ac", "2", "-c:a", "alac", "-sample_fmt", "s16p",
             "-metadata", "title=只为你唱", "-metadata", "artist=林志炫", "-metadata", "album=测试专辑", alac44File.path])
        precondition(genAlac44.0 == 0)
        let alac44Preflight = BridgeModel.preflightFolderFormats([alac44File], profile: classicProfile)
        precondition(alac44Preflight?.directCount == 1 && alac44Preflight?.sameSpecConvertCount == 0 && alac44Preflight?.highResDeferredCount == 0)
        let alac44Plan = try classicService.prepare(files: [(alac44File, alac44Folder)], device: classicFixture, missing: 0) { _ in }
        defer { try? manager.removeItem(at: alac44Plan.workspace) }
        precondition(alac44Plan.summary == NativePlanSummary(additions: 1, existing: 0, conversions: 0) && alac44Plan.assessment?.sameSpecCount == 0)
        let alac44Result = try classicService.execute(alac44Plan) { _ in }
        precondition(alac44Result.completed == 1)
        print("PASS: v9.8 folder preflight & lossless import (FLAC on SysInfo-less Classic 3G, 96kHz ALAC -> 48kHz ALAC, 44.1kHz ALAC direct copy)")
        print("PASS: strict ALAC PCM equality; high-resolution deferral; \(NativeAudioTools.resamplerName) + 16-bit conversion; engine copy-only plan; readback/repeat; originals preserved")
        print("PASS: production importer with isolated mount validator; ready/deferred split; no-op first stage; second-stage database backup/write/readback")
    }
}
