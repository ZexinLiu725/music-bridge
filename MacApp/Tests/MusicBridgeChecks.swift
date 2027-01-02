import Foundation

@main
struct BridgeChecks {
    @MainActor
    static func main() async throws {
        precondition(PlaylistSource.identify("https://music.apple.com/cn/playlist/example/pl.abc") == .apple)
        precondition(PlaylistSource.identify("https://music.163.com/#/playlist?id=123") == .netease)
        precondition(PlaylistSource.identify("https://music.163.com/playlist?id=123") == .netease)
        precondition(PlaylistSource.identify("分享张国荣的专辑《REMEMBRANCE Leslie》https://163cn.tv/bjJ68pFq (@网易云音乐)") == .netease)
        precondition(PlaylistSource.identify("https://music.163.com/album?id=162353328") == .netease)
        precondition(PlaylistSource.identify("https://music.163.com/song?id=456") == .netease)
        precondition(PlaylistSource.identify("https://y.music.163.com/m/song?id=186016") == .netease)
        precondition(PlaylistSource.identify("https://y.music.163.com/m/playlist?id=4909747140") == .netease)
        // NetEase /api/song/detail returns `album` + `artists` + `duration` (NOT `al` / `dt`):
        do {
            let v1SongJSON = Data("""
            {"code":200,"songs":[{"id":186016,"name":"晴天","artists":[{"name":"周杰伦"}],"album":{"picUrl":"http://p1.music.126.net/test.jpg"},"duration":269000}]}
            """.utf8)
            let parsed = try PlaylistSelection.parseSong(v1SongJSON, id: "186016")
            precondition(parsed.name == "晴天" && parsed.tracks.count == 1 && parsed.tracks[0].artist == "周杰伦" && parsed.tracks[0].durationMs == 269000)
        }
        precondition(PlaylistSource.identify("https://music.163.com/#/song?id=456") == .netease)
        precondition(PlaylistSource.identify("https://music.apple.com/cn/song/example/123456") == .apple)
        precondition(PlaylistSource.identify("https://music.apple.com/cn/album/example/123456?i=789") == .apple)
        precondition(PlaylistSource.identify("https://music.apple.com/cn/album/example/123456") == .apple)
        precondition(PlaylistSource.isAppleAlbumURL(URL(string: "https://music.apple.com/cn/album/example/123456")!))
        precondition(!PlaylistSource.isAppleAlbumURL(URL(string: "https://music.apple.com/cn/album/example/123456?i=789")!))
        precondition(!PlaylistSource.isAppleAlbumURL(URL(string: "https://music.apple.com/cn/song/example/123456")!))
        // Album links whose slug carries raw Chinese characters (copied
        // from share text or an address bar, not percent-encoded) must
        // still be recognized, and come out percent-encoded.
        precondition(PlaylistSource.identify("https://music.apple.com/cn/album/private-corner迷你音樂會/1443324127") == .apple)
        precondition(PlaylistSource.extractURL("https://music.apple.com/cn/album/private-corner迷你音樂會/1443324127")?.absoluteString
            == "https://music.apple.com/cn/album/private-corner%E8%BF%B7%E4%BD%A0%E9%9F%B3%E6%A8%82%E6%9C%83/1443324127")
        precondition(PlaylistSource.identify("分享張學友的專輯《Private Corner迷你音樂會》https://music.apple.com/cn/album/private-corner迷你音樂會/1443324127") == .apple)
        precondition(PlaylistSource.identify("https://music.apple.com/cn/album/private-corner%E8%BF%B7%E4%BD%A0%E9%9F%B3%E6%A8%82%E6%9C%83/1443324127") == .apple)
        // Update check: release tags pack major/minor (v82 = 8.2), and
        // only app releases count — component packs must never be
        // picked, drafts and prereleases are skipped.
        precondition(UpdateChecker.version(fromTag: "app-2026-12-04-v82")?.major == 8 && UpdateChecker.version(fromTag: "app-2026-12-04-v82")?.minor == 2)
        precondition(UpdateChecker.version(fromTag: "app-2026-12-01-v8")?.major == 8 && UpdateChecker.version(fromTag: "app-2026-12-01-v8")?.minor == 0)
        precondition(UpdateChecker.version(fromTag: "app-2026-11-16-v6")?.major == 6 && UpdateChecker.version(fromTag: "app-2026-11-16-v6")?.minor == 0)
        precondition(UpdateChecker.version(fromTag: "components-5") == nil)
        precondition(UpdateChecker.version(fromShortVersion: "8.2")?.major == 8 && UpdateChecker.version(fromShortVersion: "8.2")?.minor == 2)
        precondition(UpdateChecker.isNewer((8, 2), than: (8, 1)))
        precondition(UpdateChecker.isNewer((9, 0), than: (8, 2)))
        precondition(!UpdateChecker.isNewer((8, 2), than: (8, 2)))
        precondition(!UpdateChecker.isNewer((8, 1), than: (8, 2)))
        let releasesJSON = Data("""
        [{"tag_name":"components-6","name":"组件包 v6","html_url":"https://github.com/ZexinLiu725/music-bridge/releases/tag/components-6","draft":false,"prerelease":false},
         {"tag_name":"app-2026-12-10-v83","name":"Music Bridge v8.3","html_url":"https://github.com/ZexinLiu725/music-bridge/releases/tag/app-2026-12-10-v83","draft":true,"prerelease":false},
         {"tag_name":"app-2026-12-04-v82","name":"Music Bridge v8.2","html_url":"https://github.com/ZexinLiu725/music-bridge/releases/tag/app-2026-12-04-v82","draft":false,"prerelease":false}]
        """.utf8)
        let picked = UpdateChecker.pickAppRelease(from: releasesJSON)
        precondition(picked?.tag == "app-2026-12-04-v82" && picked?.displayVersion == "v8.2")
        precondition(UpdateChecker.pickAppRelease(from: Data("not json".utf8)) == nil)
        let albumJSON = Data("""
        {"code":200,"album":{"id":162353328,"name":"REMEMBRANCE Leslie","size":2,"picUrl":"https://example.com/a.jpg"},"songs":[{"name":"第一首","ar":[{"name":"张国荣"}]},{"name":"第二首","ar":[{"name":"张国荣"}]}]}
        """.utf8)
        let album = try PlaylistSelection.parseAlbum(albumJSON, id: "162353328")
        precondition(album.name == "REMEMBRANCE Leslie" && album.tracks.map(\.title) == ["第一首", "第二首"])
        do { _ = try PlaylistSelection.parseAlbum(albumJSON, id: "1"); preconditionFailure("Wrong album accepted") } catch {}
        let songJSON = Data("""
        {"code":200,"songs":[{"id":456,"name":"单曲一首","ar":[{"name":"歌手甲"}],"al":{"name":"某专辑","picUrl":"https://example.com/s.jpg"},"dt":123000}]}
        """.utf8)
        let song = try PlaylistSelection.parseSong(songJSON, id: "456")
        precondition(song.name == "单曲一首" && song.tracks.count == 1 && song.tracks[0].neteaseID == "456" && song.tracks[0].durationMs == 123000)
        do { _ = try PlaylistSelection.parseSong(songJSON, id: "1"); preconditionFailure("Wrong song accepted") } catch {}
        for value in ["https://music.apple.com.attacker.example/cn/playlist/x/pl.abc", "https://music.apple.com@attacker.example/playlist/pl.abc", "file:///tmp/playlist", "https://example.com/playlist/123"] {
            precondition(PlaylistSource.identify(value) == nil)
        }
        let suite = "MusicBridgeChecks.\(UUID().uuidString)"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var devices: [IPodDevice] = []
        let root = URL(fileURLWithPath: "/does-not-exist")
        let model = BridgeModel(root: root, preferences: preferences,
                                deviceProvider: { devices }, monitorDevices: false)
        defer { model.shutdown() }
        precondition(model.device == nil && !model.canImport && model.deviceStatus == "等待连接")
        // The default tier has been lossless (48 kHz cap) since
        // 2026-11-05; this block used to expect the old hi-res default.
        precondition(model.quality == .lossless)
        // Download loop guard & multi-region Apple Music playlist recognition:
        var loopDetector = DownloadLoopGuard.ProgressLoopDetector()
        var loopTripped = false
        for value in [0.0, 5, 11, 0, 6, 11, 0] {
            if loopDetector.observe(percent: value, decrypting: true) { loopTripped = true }
        }
        precondition(loopTripped && loopDetector.resets >= 2)
        var healthyDetector = DownloadLoopGuard.ProgressLoopDetector()
        for value in [0.0, 11, 40, 80, 100] {
            precondition(!healthyDetector.observe(percent: value, decrypting: true))
        }
        // Multi-track playlist transitions (100% -> 0% across many songs) must NEVER trigger loop termination:
        var multiTrackDetector = DownloadLoopGuard.ProgressLoopDetector()
        for value in [0.0, 50, 100, 0, 50, 100, 0, 50, 100, 0, 45, 100] {
            precondition(!multiTrackDetector.observe(percent: value, decrypting: true))
        }
        var oneResetDetector = DownloadLoopGuard.ProgressLoopDetector()
        for value in [0.0, 11, 0, 50, 100] {
            precondition(!oneResetDetector.observe(percent: value, decrypting: true))
        }
        precondition(DownloadLoopGuard.maxAttempts == 3)
        precondition(DownloadLoopGuard.backoffSeconds(attemptsUsed: 1) == 5)
        precondition(DownloadLoopGuard.backoffSeconds(attemptsUsed: 2) == 15)
        precondition(DownloadLoopGuard.backoffSeconds(attemptsUsed: 3) == nil)
        let myPlaylist = "https://music.apple.com/my/playlist/kpop-fav/pl.u-NpXmmWGI4xNooWP"
        precondition(PlaylistSource.identify(myPlaylist) == .apple)
        precondition(DownloadLoopGuard.storefront(from: myPlaylist) == "my")
        precondition(DownloadLoopGuard.configStorefront(from: "storefront: \"cn\"\n") == "cn")
        precondition(DownloadLoopGuard.configStorefront(from: DownloadConfiguration.settingStorefront("my", in: "storefront: \"cn\"\n")) == "my")
        precondition(AppleMusicCatalogClient.preferredLanguageTag(for: "cn") == "zh-Hans-CN")
        precondition(AppleMusicCatalogClient.preferredLanguageTag(for: "sg") == "zh-Hans-CN")
        precondition(AppleMusicCatalogClient.preferredLanguageTag(for: "tw") == "zh-Hant-TW")
        precondition(AppleMusicCatalogClient.preferredLanguageTag(for: "hk") == "zh-Hant-HK")
        precondition(AppleMusicCatalogClient.preferredLanguageTag(for: "au") == nil)
        precondition(AppleMusicCatalogClient.preferredLanguageTag(for: "my") == nil)
        precondition(AppleMusicCatalogClient.containsCJK("晴天"))
        precondition(!AppleMusicCatalogClient.containsCJK("Sunny Day"))
        // Legacy v8.6 config.yaml migration (preserving user proxy / storefront across ~/MusicBridge root switch):
        do {
            let migDir = FileManager.default.temporaryDirectory.appendingPathComponent("ConfigMigrate-\(UUID())", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: migDir) }
            let oldRoot = migDir.appendingPathComponent("old-downloads", isDirectory: true)
            let newRoot = migDir.appendingPathComponent("new-musicbridge", isDirectory: true)
            try FileManager.default.createDirectory(at: oldRoot, withIntermediateDirectories: true)
            let unrelatedYAML = migDir.appendingPathComponent("unrelated.yaml")
            try "hello: world\n".write(to: unrelatedYAML, atomically: true, encoding: .utf8)
            let legacyYAML = oldRoot.appendingPathComponent("config.yaml")
            try "lite-server: \"http://127.0.0.1:12340\"\nalac-save-folder: AM-DL downloads\nstorefront: \"hk\"\nproxy: \"http://127.0.0.1:7890\"\n".write(to: legacyYAML, atomically: true, encoding: .utf8)
            let picked = BridgeModel.migrateLegacyConfigIfNeeded(to: newRoot, candidates: [unrelatedYAML, legacyYAML])
            precondition(picked == legacyYAML)
            let migratedText = try String(contentsOf: newRoot.appendingPathComponent("config.yaml"), encoding: .utf8)
            precondition(migratedText.contains("proxy: \"http://127.0.0.1:7890\"") && DownloadLoopGuard.configStorefront(from: migratedText) == "hk")
            // Never overwrite an already-existing config.yaml in targetRoot:
            precondition(BridgeModel.migrateLegacyConfigIfNeeded(to: newRoot, candidates: [legacyYAML]) == nil)
        }
        // QQ Music link recognition across web, mobile taoge, ryqq_v2, and c6 short share URLs:
        precondition(PlaylistSource.identify("https://y.qq.com/n/ryqq/playlist/1234567890") == .qq)
        precondition(PlaylistSource.identify("https://y.qq.com/n/ryqq_v2/playlist/1234567890") == .qq)
        precondition(PlaylistSource.identify("https://i.y.qq.com/n2/m/share/details/taoge.html?id=1234567890") == .qq)
        precondition(PlaylistSource.identify("https://y.qq.com/w/taoge.html?tid=1234567890") == .qq)
        precondition(PlaylistSource.identify("https://c6.y.qq.com/base/fcgi-bin/u?__=AbCdEf123") == .qq)
        precondition(PlaylistSource.identify("分享歌单《深夜》https://c6.y.qq.com/base/fcgi-bin/u?__=AbCdEf123 (@QQ音乐)") == .qq)
        precondition(PlaylistSource.identify("https://y.qq.com/n/ryqq/songDetail/0039MnYb0qxYhV") == .qq)
        precondition(PlaylistSource.identify("https://y.qq.com/n/ryqq/albumDetail/000MkMni19ClKG") == .qq)
        precondition(PlaylistSource.identify("https://i.y.qq.com/n2/m/share/details/album.html?albummid=000MkMni19ClKG") == .qq)
        precondition(PlaylistSource.identify("https://i.y.qq.com/n2/m/share/details/song.html?songmid=0039MnYb0qxYhV") == .qq)
        // Corrupt/empty-shell m4a guard (754-byte fMP4 init-only file must be rejected):
        do {
            let badFile = FileManager.default.temporaryDirectory.appendingPathComponent("shell-\(UUID()).m4a")
            try Data(repeating: 0, count: 754).write(to: badFile)
            defer { try? FileManager.default.removeItem(at: badFile) }
            precondition(!BridgeModel.isValidAudioFile(badFile))
        }
        let wrapper = URL(string: "http://127.0.0.1:12340")!
        let urls = ["https://music.apple.com/cn/playlist/example/pl.abc"]
        let defaultArguments = DownloaderRunner.arguments(urls: urls, wrapperURL: wrapper, quality: model.quality)
        precondition(defaultArguments == ["--lite-server", wrapper.absoluteString, "--alac-max", "48000", "--json"] + urls)
        precondition(!defaultArguments.contains("--aac") && !defaultArguments.contains("--atmos"))
        model.quality = .hiRes
        let highArguments = DownloaderRunner.arguments(urls: urls, wrapperURL: wrapper, quality: model.quality)
        precondition(highArguments == ["--lite-server", wrapper.absoluteString, "--alac-max", "192000", "--json"] + urls)
        precondition(!highArguments.contains("--aac") && !highArguments.contains("--atmos"))
        model.quality = .lossless
        model.originalCover = false
        precondition(DownloaderRunner.arguments(urls: urls, wrapperURL: wrapper, quality: model.quality).contains("48000"))
        let restored = BridgeModel(root: root, preferences: preferences, deviceProvider: { [] }, monitorDevices: false)
        precondition(restored.quality == .lossless)
        precondition(!restored.originalCover)
        restored.shutdown()
        let volume = URL(fileURLWithPath: "/Volumes/Fixture", isDirectory: true)
        devices = [IPodDevice(name: "实际卷名", rootURL: volume, musicURL: volume.appendingPathComponent("Music"), writeState: .readOnly, isRockbox: true)]
        model.refreshDevice()
        precondition(model.device?.name == "实际卷名" && model.device?.rootURL == volume)
        precondition(model.deviceStatus == "设备只读" && !model.canImport)
        model.importMusic()
        precondition(!model.importing)
        devices = [IPodDevice(name: "实际卷名", rootURL: volume, musicURL: volume.appendingPathComponent("Music"), writeState: .unknown, isRockbox: true)]
        model.refreshDevice()
        precondition(model.deviceStatus == "权限待确认" && !model.canImport)
        devices = [IPodDevice(name: "实际卷名", rootURL: volume, musicURL: volume.appendingPathComponent("Music"), writeState: .writable, isRockbox: true)]
        model.refreshDevice()
        precondition(model.deviceStatus == "已挂载" && model.canImport)
        let phaseBeforeImport = model.phase
        model.importing = true
        model.startOrStop()
        model.stop()
        precondition(model.importing && !model.busy && model.phase == phaseBeforeImport)
        model.importing = false
        devices = []
        model.refreshDevice()
        precondition(model.device == nil && model.deviceStatus == "等待连接" && !model.canImport)
        model.source = "https://music.apple.com/cn/playlist/example/pl.abc"
        model.startOrStop()
        precondition(model.busy)
        model.stop()
        try await Task.sleep(for: .milliseconds(400))
        precondition(!model.busy && model.completed == 0 && model.phase == "已停止")
        precondition(model.completed == 0 && model.percent == 0 && !model.importing)
        try testPointerAndConfiguration()
        try testImportDestinations()
        if let fixture = ProcessInfo.processInfo.environment["MUSICBRIDGE_TEST_VOLUME"] {
            try testRockboxMountedFixture(URL(fileURLWithPath: fixture))
        }
        try testNativeImportSafety()
        try DeviceDiscoveryChecks.run()
        try IPodKnowledgeChecks.run()
        try NativeEngineChecks.run()
        try testDownloadProgressAndLibraryConfiguration()
        try testPlaylistPreparation()
        try await testReadinessCancellationAndOutput()
        try await testOverseasLoopAndLifecycleRegression()
        try await testV100FourImprovementsRegression()
        try testV101PodkitInstallAndIntegrityRegression()
        try await testV102LoginRaceAndFalseSessionRegression()
        try testV103FFmpegPackAndPathRegression()
        print("PASS: device/import guards; quality/cover persistence; real launch arguments; cancellation; bounded motion/accessibility; config preservation; import path containment; stale readiness and EOF output")
    }

    static func testNativeImportSafety() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeNative-\(UUID())")
        defer { try? manager.removeItem(at: base) }
        let volume = base.appendingPathComponent("Stock")
        let database = volume.appendingPathComponent("iPod_Control/iTunes/iTunesDB")
        try manager.createDirectory(at: database.deletingLastPathComponent(), withIntermediateDirectories: true)
        let contents = Data("mhbd synthetic database fixture".utf8)
        try contents.write(to: database)
        let detector = IPodImporter()
        let stock = detector.detectDevice(at: volume)!
        precondition(stock.hasNativeDatabase && !stock.isRockbox)
        precondition(!manager.fileExists(atPath: volume.appendingPathComponent("Music").path))
        precondition(stock.resolvedMode(.automatic) == .native && stock.resolvedMode(.rockbox) == nil)
        try manager.createDirectory(at: volume.appendingPathComponent(".rockbox"), withIntermediateDirectories: true)
        let dual = detector.detectDevice(at: volume)!
        precondition(dual.resolvedMode(.automatic) == .rockbox && dual.resolvedMode(.native) == .native)
        let rock = IPodDevice(name: "Rock", rootURL: volume, musicURL: volume.appendingPathComponent("Music"), writeState: .writable, isRockbox: true)
        precondition(rock.resolvedMode(.native) == nil && rock.resolvedMode(.rockbox) == .rockbox)
        let config = NativeIPodImporter.configuration(source: base.appendingPathComponent("含 空格/\"quoted\""))
        precondition(config.contains("cleanArtists = false") && config.contains("checkArtwork = false"))
        precondition(!config.contains("\\/"))
        let args = NativeIPodImporter.arguments(config: base.appendingPathComponent("config.toml"), device: dual, dryRun: true)
        precondition(args.contains("--dry-run") && args.contains("--skip-upgrades"))
        precondition(!args.contains("--delete") && !args.contains("--check-artwork") && !args.contains("--force-metadata"))
        let valid: [String: Any] = ["success": true, "dryRun": true,
            "plan": ["tracksToAdd": 2, "tracksExisting": 1, "tracksToTranscode": 0, "tracksToCopy": 2,
                     "tracksToRemove": 0, "tracksToUpdate": 0, "tracksToUpgrade": 0],
            "operations": [["type": "copy", "track": "a } quoted song"], ["type": "copy", "track": "b"]]]
        let encoded = try JSONSerialization.data(withJSONObject: valid, options: .prettyPrinted)
        let parsed = try NativeIPodImporter.parsePlan(encoded, sourceCount: 3)
        precondition(parsed == NativePlanSummary(additions: 2, existing: 1, conversions: 0))
        // Non-fatal scanWarnings must not block an otherwise safe copy-only import plan:
        var withWarnings = valid
        withWarnings["scanWarnings"] = ["Large artwork resized"]
        let parsedWithWarnings = try NativeIPodImporter.parsePlan(JSONSerialization.data(withJSONObject: withWarnings), sourceCount: 3)
        precondition(parsedWithWarnings == NativePlanSummary(additions: 2, existing: 1, conversions: 0))
        var hiddenTranscode = valid
        var enginePlan = valid["plan"] as! [String: Int]
        enginePlan["tracksToTranscode"] = 1; enginePlan["tracksToCopy"] = 1
        hiddenTranscode["plan"] = enginePlan
        do { _ = try NativeIPodImporter.parsePlan(JSONSerialization.data(withJSONObject: hiddenTranscode), sourceCount: 3); preconditionFailure("Engine re-encoding accepted") } catch {}
        for key in ["tracksToRemove", "tracksToUpdate", "tracksToUpgrade"] {
            var unsafe = valid
            var plan = valid["plan"] as! [String: Int]; plan[key] = 1; unsafe["plan"] = plan
            if key == "tracksToUpdate" {
                unsafe["operations"] = [
                    ["type": "copy", "track": "a"],
                    ["type": "update-metadata", "track": "周杰伦 - 晴天", "changes": [["field": "genre", "from": "Pop", "to": "Mandopop"]]]
                ]
            }
            let unsafeData = try JSONSerialization.data(withJSONObject: unsafe)
            do { _ = try NativeIPodImporter.parsePlan(unsafeData, sourceCount: 3); preconditionFailure("Unsafe plan accepted") }
            catch let err as NativeImportError {
                let desc = err.localizedDescription
                precondition(desc.contains("新增 2 首") && desc.contains("跳过已有 1 首"))
                if key == "tracksToUpdate" {
                    precondition(desc.contains("周杰伦 - 晴天") && desc.contains("genre"))
                }
            }
        }
        // extractExistingMetadataUpdateLabels must only accept pure metadata updates with zero removals/upgrades/transcodes:
        var pureMetaUpdate = valid
        var metaPlan = valid["plan"] as! [String: Int]; metaPlan["tracksToUpdate"] = 1; pureMetaUpdate["plan"] = metaPlan
        pureMetaUpdate["operations"] = [
            ["type": "copy", "track": "新歌"],
            ["type": "update-metadata", "track": "周杰伦 - 晴天", "changes": [["field": "genre", "from": "Pop", "to": "Mandopop"]]]
        ]
        let extracted = NativeIPodImporter.extractExistingMetadataUpdateLabels(try JSONSerialization.data(withJSONObject: pureMetaUpdate))
        precondition(extracted == Set([NativeIPodImporter.normalizedMatchKey("周杰伦 - 晴天")]))
        var mixedRemoveAndUpdate = pureMetaUpdate
        var mixedPlan = metaPlan; mixedPlan["tracksToRemove"] = 1; mixedRemoveAndUpdate["plan"] = mixedPlan
        let mixedData = try JSONSerialization.data(withJSONObject: mixedRemoveAndUpdate)
        precondition(NativeIPodImporter.extractExistingMetadataUpdateLabels(mixedData) == nil)
        do { _ = try NativeIPodImporter.parsePlan(encoded, sourceCount: 4); preconditionFailure("Missing source accepted") } catch {}
        do { _ = try NativeIPodImporter.parsePlan(Data("{} trailing".utf8), sourceCount: 3); preconditionFailure("Invalid output accepted") } catch {}
        let success = Data("{\"success\":true,\"dryRun\":false,\"result\":{\"completed\":2,\"failed\":0}}".utf8)
        let completed = try NativeIPodImporter.parseResult(success, exitStatus: 0)
        precondition(completed == 2)
        do { _ = try NativeIPodImporter.parseResult(success, exitStatus: 1); preconditionFailure("Failed process accepted") } catch {}
        let failure = Data("{\"success\":false,\"dryRun\":false,\"result\":{\"completed\":1,\"failed\":1}}".utf8)
        do { _ = try NativeIPodImporter.parseResult(failure + Data("\n".utf8) + success, exitStatus: 0); preconditionFailure("Partial failure accepted") } catch {}
        // Even a directory resembling an iPod cannot pass the actual-volume identity guard.
        let engine = NativeIPodImporter(root: base)
        let fixturePlan = NativeImportPlan(id: UUID(), device: stock, engine: base.appendingPathComponent("unused-engine"),
            workspace: base, sourceCount: 0, missing: 0,
            summary: NativePlanSummary(additions: 0, existing: 0, conversions: 0), databaseFiles: [:], stagedFiles: [:])
        do { _ = try engine.execute(fixturePlan, progress: { _ in }); preconditionFailure("Non-volume accepted") }
        catch NativeImportError.invalidDevice {}
        let finalContents = try Data(contentsOf: database)
        precondition(finalContents == contents)
        print("PASS: stock detection without Music/; dual-system routing; additive-only plans; malformed and partial results rejected; fixture database unchanged")
    }

    static func testPlaylistPreparation() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgePlaylist-\(UUID())")
        defer { try? manager.removeItem(at: base) }
        let downloads = base.appendingPathComponent("AM-DL downloads")
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        func run(_ executable: String, _ args: [String]) throws -> Data {
            let task = Process(); task.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/" + executable)
            task.arguments = args
            let pipe = Pipe(); task.standardOutput = pipe; task.standardError = FileHandle.nullDevice; task.standardInput = FileHandle.nullDevice
            try task.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
            precondition(task.terminationStatus == 0); return data
        }
        let cover = base.appendingPathComponent("cover.jpg")
        _ = try run("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "color=c=blue:s=32x32", "-frames:v", "1", cover.path])
        for index in 1...3 {
            _ = try run("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "0.1",
                                   "-c:a", "alac", "-metadata", "title=歌曲\(index)", "-metadata", "artist=歌手\(index)",
                                   "-metadata", "album=原专辑\(index)", downloads.appendingPathComponent("\(index).m4a").path])
        }
        let withCover = downloads.appendingPathComponent("covered.m4a")
        _ = try run("ffmpeg", ["-v", "error", "-i", downloads.appendingPathComponent("2.m4a").path, "-i", cover.path,
                               "-map", "0:a", "-map", "1:v", "-c", "copy", "-disposition:v", "attached_pic", withCover.path])
        try manager.removeItem(at: downloads.appendingPathComponent("2.m4a"))
        try manager.moveItem(at: withCover, to: downloads.appendingPathComponent("2.m4a"))
        let selection = PlaylistSelection(id: "123", name: "测试/歌单", sourceURL: URL(string: "https://music.163.com/playlist?id=123")!,
                                         coverURL: URL(string: "https://p1.music.126.net/cover.jpg")!,
                                         tracks: [PlaylistSong(title: "歌曲2", artist: "歌手2"), PlaylistSong(title: "歌曲1", artist: "歌手1"),
                                                  PlaylistSong(title: "尚未下载", artist: "歌手4")])
        let library = PlaylistLibrary(root: base)
        try library.save(selection)
        precondition(library.load()?.name == selection.name)
        precondition(!PlaylistLibrary.folderName(selection).contains("/"))
        let prepared = try library.prepare(selection, coverData: Data(contentsOf: cover)) { _, _, _ in }
        precondition(prepared.files.count == 2 && prepared.originals.count == 2 && prepared.missing == 1)
        let reused = try library.prepare(selection, coverData: Data(contentsOf: cover)) { _, _, _ in }
        precondition(reused.files.map(\.url) == prepared.files.map(\.url))
        let first = try run("ffprobe", ["-v", "error", "-show_entries", "format_tags:stream=codec_name", "-of", "json", prepared.files[0].url.path])
        let object = try JSONSerialization.jsonObject(with: first) as! [String: Any]
        let tags = (object["format"] as! [String: Any])["tags"] as! [String: String]
        precondition(tags["album"] == "原专辑2")
        var singleArtist = selection
        singleArtist.tracks = [PlaylistSong(title: "甲", artist: "陈奕迅"), PlaylistSong(title: "乙", artist: "陈奕迅 & eason and the duo band")]
        precondition(PlaylistLibrary.displayAlbumArtist(for: singleArtist) == "陈奕迅")
        precondition(tags["title"] == "歌曲2" && tags["artist"] == "歌手2")
        let streams = object["streams"] as! [[String: Any]]
        precondition(streams.contains { $0["codec_name"] as? String == "alac" })
        precondition(manager.fileExists(atPath: prepared.files[0].url.deletingPathExtension().appendingPathExtension("jpg").path))
        precondition(!manager.fileExists(atPath: prepared.files[1].url.deletingPathExtension().appendingPathExtension("jpg").path))
        let preparedBytes = try Data(contentsOf: prepared.files[0].url)
        let sourceBytes = try Data(contentsOf: downloads.appendingPathComponent("2.m4a"))
        precondition(preparedBytes == sourceBytes)
        let original = try run("ffprobe", ["-v", "error", "-show_entries", "format_tags=album", "-of", "json", downloads.appendingPathComponent("2.m4a").path])
        precondition(String(decoding: original, as: UTF8.self).contains("原专辑2"))
        precondition(!PlaylistLibrary.matches(PlaylistSong(title: "歌曲1 (Live)", artist: "歌手1"), tags: ["title": "歌曲1", "artist": "歌手1"]))
        precondition(AppleMusicCatalogClient.isLiveVersion("歌曲 (2007 Live)"))
        precondition(!AppleMusicCatalogClient.isLiveVersion("Livewire"))
        let dottedAlbum = downloads.appendingPathComponent("...3mm")
        try manager.createDirectory(at: dottedAlbum, withIntermediateDirectories: true)
        try manager.moveItem(at: downloads.appendingPathComponent("3.m4a"), to: dottedAlbum.appendingPathComponent("3.m4a"))
        try Data("metadata".utf8).write(to: dottedAlbum.appendingPathComponent("._3.m4a"))
        precondition(IPodImporter().audioFiles(in: base).count == 3)
        _ = try run("ffmpeg", ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "0.1",
                               "-c:a", "flac", "-metadata", "title=FLAC歌曲", "-metadata", "artist=歌手", downloads.appendingPathComponent("4.flac").path])
        var flacSelection = selection
        flacSelection.tracks = [PlaylistSong(title: "FLAC歌曲", artist: "歌手")]
        let flacPrepared = try library.prepare(flacSelection, coverData: Data(contentsOf: cover)) { _, _, _ in }
        precondition(flacPrepared.files.first?.url.pathExtension == "flac")
        let flacProbe = try run("ffprobe", ["-v", "error", "-show_entries", "stream=codec_name", "-of", "json", flacPrepared.files[0].url.path])
        precondition(String(decoding: flacProbe, as: UTF8.self).contains("flac"))
        flacSelection.tracks.append(PlaylistSong(title: "FLAC歌曲", artist: "歌手"))
        let duplicate = try library.prepare(flacSelection, coverData: Data(contentsOf: cover)) { _, _, _ in }
        precondition(duplicate.files.count == 2 && duplicate.files[0].url != duplicate.files[1].url)
        let withoutCover = try library.prepare(flacSelection, coverData: Data()) { _, _, _ in }
        precondition(withoutCover.files.count == 2 && !manager.fileExists(atPath: withoutCover.files[0].url.deletingLastPathComponent().appendingPathComponent("cover.jpg").path))
        print("PASS: playlist membership, order, per-track artwork and original audio preservation; Live version guard")
    }

    static func testDownloadProgressAndLibraryConfiguration() throws {
        let original = "# preserve theme\nvolume: -25\ntagcache_autoupdate: off\ndatabase scan paths: /Podcasts\n"
        let configured = IPodImporter.libraryConfiguration(original)
        precondition(configured.contains("volume: -25\n"))
        precondition(configured.contains("tagcache_autoupdate: on\n"))
        precondition(configured.contains("database scan paths: /Podcasts:/Music\n"))
        precondition(IPodImporter.libraryConfiguration(configured) == configured)
        precondition(IPodImporter.libraryConfiguration("").contains("database scan paths: /\n"))
        let ioError = NSError(domain: NSPOSIXErrorDomain, code: 5)
        precondition(IPodImporter.isDeviceIOError(ioError))
        precondition(IPodImporter.isDeviceIOError(NSError(domain: NSCocoaErrorDomain, code: 512, userInfo: [NSUnderlyingErrorKey: ioError])))
        precondition(!IPodImporter.isDeviceIOError(NSError(domain: NSPOSIXErrorDomain, code: 2)))
        for name in ["database_0.tcd", "database_12.tcd", "database_idx.tcd", "database_state.tcd", "database_tmp.tcd"] {
            precondition(IPodImporter.isDatabaseIndexName(name))
        }
        for name in ["database.ignore", "database_changelog.txt", "config.cfg", "song.m4a", "../database_idx.tcd", "database_other.tcd"] {
            precondition(!IPodImporter.isDatabaseIndexName(name))
        }
        let pictureFlow = "zoom: 100\r\ncache version: 5\r\nlast album: 8\r\nart cache pos: 9\r\nart cache inspected: 9\r\n"
        let rebuilt = IPodImporter.pictureFlowRebuildConfiguration(pictureFlow)
        precondition(rebuilt.contains("zoom: 100\r\n") && rebuilt.contains("cache version: 0\r\n"))
        precondition(rebuilt.contains("last album: 0\r\n") && rebuilt.contains("art cache inspected: 0\r\n"))
        precondition(IPodImporter.pictureFlowRebuildConfiguration(rebuilt) == rebuilt)

        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeProgress-\(UUID())")
        defer { try? manager.removeItem(at: base) }
        let downloads = base.appendingPathComponent("AM-DL downloads")
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        let service = IPodImporter()
        let baseline = service.snapshotAudioFiles(in: base)
        let partial = downloads.appendingPathComponent("unfinished.m4a")
        try Data("incomplete audio".utf8).write(to: partial)
        let song = downloads.appendingPathComponent("finished.m4a")
        let encoder = Process()
        encoder.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        encoder.arguments = ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "0.1", "-c:a", "alac", song.path]
        encoder.standardInput = FileHandle.nullDevice
        try encoder.run()
        encoder.waitUntilExit()
        precondition(encoder.terminationStatus == 0)
        let first = service.downloadProgress(in: base, comparedTo: baseline, lastScan: [:], verified: [:])
        precondition(first.verified.isEmpty)
        let second = service.downloadProgress(in: base, comparedTo: baseline, lastScan: first.current, verified: first.verified)
        precondition(second.verified.count == 1 && second.verified.keys.first?.lastPathComponent == "finished.m4a")
        try manager.removeItem(at: song)
        let third = service.downloadProgress(in: base, comparedTo: baseline, lastScan: second.current, verified: second.verified)
        precondition(third.verified.isEmpty)
        print("PASS: live completed count excludes partial audio; removed outputs disappear; Rockbox settings preserve user values and are idempotent")
    }

    static func testPointerAndConfiguration() throws {
        let zero = SurfacePointer.normalized(location: CGPoint(x: CGFloat.nan, y: 10), size: CGSize(width: 100, height: 100))
        precondition(zero == SurfacePointer())
        precondition(SurfacePointer.normalized(location: .zero, size: .zero) == SurfacePointer())
        let pointer = SurfacePointer.normalized(location: CGPoint(x: 900, y: -900), size: CGSize(width: 100, height: 100))
        precondition(pointer == SurfacePointer(x: 1, y: -1))
        let offset = pointer.offset(hovered: true, reducedMotion: false, active: true, editing: false)
        precondition(abs(offset.width) <= 1.4 && abs(offset.height) <= 3)
        precondition(pointer.offset(hovered: true, reducedMotion: true, active: true, editing: false) == .zero)
        precondition(pointer.offset(hovered: true, reducedMotion: false, active: false, editing: false) == .zero)
        precondition(pointer.offset(hovered: true, reducedMotion: false, active: true, editing: true) == .zero)
        let configuration = "name: unchanged\nembed-cover: true\nnext-option: unchanged\n"
        precondition(DownloadConfiguration.settingCover(false, in: configuration) == "name: unchanged\nembed-cover: false\nnext-option: unchanged\n")
        precondition(DownloadConfiguration.settingCover(true, in: "name: unchanged") == "name: unchanged\nembed-cover: true\n")
        var buffer = OutputLineBuffer()
        precondition(buffer.append(Data("one\r\ntwo\rpar".utf8)) == ["one", "two"])
        precondition(buffer.append(Data("tial".utf8), endOfFile: true) == ["partial"])
        precondition(buffer.append(Data(), endOfFile: true).isEmpty)
        var longLine = OutputLineBuffer()
        precondition(longLine.append(Data(repeating: 65, count: 100_000)).isEmpty)
        precondition(longLine.append(Data(), endOfFile: true).first?.count == 65_536)
    }

    static func testImportDestinations() throws {
        precondition(IPodImporter.rockboxFormatIssue(extension: "m4a", codec: "alac") == nil)
        precondition(IPodImporter.rockboxFormatIssue(extension: "M4A", codec: "aac") == nil)
        precondition(IPodImporter.rockboxFormatIssue(extension: "flac", codec: "flac") == nil)
        precondition(IPodImporter.rockboxFormatIssue(extension: "m4a", codec: "flac") != nil)
        precondition(IPodImporter.rockboxFormatIssue(extension: "flac", codec: nil) != nil)
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeImportChecks-\(UUID())")
        defer { try? manager.removeItem(at: base) }
        let source = base.appendingPathComponent("Downloads")
        let volume = base.appendingPathComponent("Device")
        let music = volume.appendingPathComponent("Music")
        let outside = base.appendingPathComponent("Outside")
        for directory in [source, music, outside] { try manager.createDirectory(at: directory, withIntermediateDirectories: true) }
        let device = IPodDevice(name: "Fixture", rootURL: volume, musicURL: music, writeState: .writable, isRockbox: true)
        let service = IPodImporter()
        precondition(service.safeDestination(for: source.appendingPathComponent("album/song.m4a"), sourceRoot: source, device: device) != nil)
        precondition(service.safeDestination(for: outside.appendingPathComponent("song.m4a"), sourceRoot: source, device: device) == nil)
        try manager.createSymbolicLink(at: music.appendingPathComponent("escaped"), withDestinationURL: outside)
        precondition(service.safeDestination(for: source.appendingPathComponent("escaped/song.m4a"), sourceRoot: source, device: device) == nil)
        try manager.createSymbolicLink(at: music.appendingPathComponent("dangling"), withDestinationURL: outside.appendingPathComponent("missing"))
        precondition(service.safeDestination(for: source.appendingPathComponent("dangling/song.m4a"), sourceRoot: source, device: device) == nil)
        try manager.createSymbolicLink(atPath: music.appendingPathComponent("loop").path, withDestinationPath: "loop")
        precondition(service.safeDestination(for: source.appendingPathComponent("loop/song.m4a"), sourceRoot: source, device: device) == nil)
        try manager.createSymbolicLink(at: source.appendingPathComponent("outside-source"), withDestinationURL: outside)
        precondition(service.safeDestination(for: source.appendingPathComponent("outside-source/song.m4a"), sourceRoot: source, device: device) == nil)
        let report = service.importFiles([(source.appendingPathComponent("song.m4a"), source)], to: device)
        precondition(report.imported == 0 && !report.messages.isEmpty)
        precondition(!manager.fileExists(atPath: music.appendingPathComponent("song.m4a").path))
    }

    static func testRockboxMountedFixture(_ volume: URL) throws {
        let manager = FileManager.default
        precondition(manager.fileExists(atPath: volume.appendingPathComponent(".musicbridge-test-fixture").path))
        let music = volume.appendingPathComponent("Music"), rockbox = volume.appendingPathComponent(".rockbox")
        try manager.createDirectory(at: music, withIntermediateDirectories: true)
        try manager.createDirectory(at: rockbox, withIntermediateDirectories: true)
        let config = rockbox.appendingPathComponent("config.cfg")
        try Data("volume: -25\n".utf8).write(to: config)
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeRockbox-\(UUID())")
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        let song = base.appendingPathComponent("测试.flac")
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        process.arguments = ["-v", "error", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=stereo", "-t", "0.1", "-c:a", "flac", song.path]
        process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit(); precondition(process.terminationStatus == 0)
        let uuid = try volume.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
        let device = IPodDevice(name: "Temporary fixture", rootURL: volume, musicURL: music, writeState: .writable, isRockbox: true, volumeIdentifier: uuid)
        let service = IPodImporter()
        let files = [(url: song, root: base)]
        let stale = try service.preview(files, device: device, playlistName: "测试", playlistID: "123", missing: 0)
        let originalAudio = try Data(contentsOf: song)
        try Data("changed".utf8).write(to: song)
        do { try service.validatePreview(stale); preconditionFailure("Changed source accepted") } catch {}
        try originalAudio.write(to: song)
        let preview = try service.preview(files, device: device, playlistName: "测试", playlistID: "123", missing: 0)
        precondition(preview.ready.count == 1 && preview.ready[0].spec?.codec == "flac")
        do { try service.validatePreview(preview) }
        catch { throw NSError(domain: "RockboxFixture.initialValidation", code: 1, userInfo: [NSUnderlyingErrorKey: error]) }
        let report = service.importFiles(files, to: device, expectedSignatures: [song: preview.ready[0].signature!], playlistID: "123", playlistName: "多歌手")
        precondition(report.imported == 1 && report.failedFiles == 0 && !report.interrupted)
        let playlist = try String(contentsOf: music.appendingPathComponent("多歌手-123.m3u8"), encoding: .utf8)
        precondition(playlist == "#EXTM3U\n/Music/测试.flac\n")
        let retainedConfig = try Data(contentsOf: config)
        precondition(retainedConfig == Data("volume: -25\n".utf8))
        let repeated = try service.preview(files, device: device, playlistName: "测试", playlistID: "123", missing: 0)
        precondition(repeated.ready.count == 1 && repeated.items[0].status.contains("内容一致"))
        let repeatReport = service.importFiles(files, to: device, expectedSignatures: [song: repeated.ready[0].signature!], playlistID: "123", playlistName: "多歌手")
        precondition(repeatReport.alreadyPresent == 1 && repeatReport.libraryInstruction?.contains("多歌手-123.m3u8") == true)
        let second = base.appendingPathComponent("另一首.flac")
        try manager.copyItem(at: song, to: second)
        let secondFiles = [(url: second, root: base)]
        let secondPreview = try service.preview(secondFiles, device: device, playlistName: "测试", playlistID: "123", missing: 0)
        let collision = service.importFiles(secondFiles, to: device, expectedSignatures: [second: secondPreview.ready[0].signature!], playlistID: "123", playlistName: "多歌手")
        precondition(collision.imported == 1 && collision.libraryInstruction?.contains("多歌手-123-") == true)
        let retainedPlaylist = try String(contentsOf: music.appendingPathComponent("多歌手-123.m3u8"), encoding: .utf8)
        precondition(retainedPlaylist == playlist)
        let third = base.appendingPathComponent("歌手甲-重复.flac")
        try manager.copyItem(at: song, to: third)
        let mixed = [(url: second, root: base), (url: song, root: base), (url: third, root: base)]
        let mixedPreview = try service.preview(mixed, device: device, playlistName: "不同歌手的歌单", playlistID: "456", missing: 0)
        precondition(mixedPreview.ready.count == 3)
        let signatures = Dictionary(uniqueKeysWithValues: mixedPreview.ready.map { ($0.url, $0.signature!) })
        let mixedReport = service.importFiles(mixed, to: device, expectedSignatures: signatures, playlistID: "456")
        precondition(mixedReport.imported == 1 && mixedReport.alreadyPresent == 2)
        let mixedPlaylist = try String(contentsOf: music.appendingPathComponent("MusicBridge-456.m3u8"), encoding: .utf8)
        precondition(mixedPlaylist == "#EXTM3U\n/Music/另一首.flac\n/Music/测试.flac\n/Music/歌手甲-重复.flac\n")
        print("PASS: Rockbox preview, mounted copy, M3U8 order, preserved config, repeated import and stale source guard")
    }

    @MainActor
    static func testReadinessCancellationAndOutput() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeRunnerChecks-\(UUID())")
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }
        try "embed-cover: true\n".write(to: base.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let first = base.appendingPathComponent("first")
        let second = base.appendingPathComponent("second")
        try "#!/bin/sh\nprintf first-launched > first-marker\n".write(to: first, atomically: true, encoding: .utf8)
        try "#!/bin/sh\nprintf 'second-output-without-newline'\n".write(to: second, atomically: true, encoding: .utf8)
        for url in [first, second] { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        var probes: [(Result<Void, Error>) -> Void] = []
        let runner = DownloaderRunner(statusProbe: { _, completion in probes.append(completion) })
        defer { runner.stop() }
        var output: [String] = []
        runner.onOutput = { output.append($0) }
        let wrapper = URL(string: "http://127.0.0.1:12340")!
        runner.start(binaryPath: first.path, workingDirectory: base.path, urls: [], wrapperLauncherPath: nil,
                     wrapperURL: wrapper, quality: .hiRes, completion: { _ in })
        precondition(probes.count == 1)
        runner.stop()
        runner.start(binaryPath: second.path, workingDirectory: base.path, urls: [], wrapperLauncherPath: nil,
                     wrapperURL: wrapper, quality: .hiRes, completion: { _ in })
        precondition(probes.count == 2)
        probes[0](.success(()))
        probes[1](.success(()))
        try await Task.sleep(for: .milliseconds(250))
        for _ in 0..<40 where !output.contains("second-output-without-newline") {
            try await Task.sleep(for: .milliseconds(50))
        }
        precondition(!manager.fileExists(atPath: base.appendingPathComponent("first-marker").path))
        precondition(output.contains("second-output-without-newline"), "Unexpected runner output: \(output)")
    }

    /// v9.9 end-to-end regression suite covering the three required scenarios:
    /// 1) Overseas (AU) download API failure with oscillating progress & cover.tmp-* artifact
    /// 2) Decryption/muxing failure with corrupt 754-byte m4a shell & *.tmp-* artifact
    /// 3) Healthy download with valid 44.1kHz ALAC file landing on disk
    @MainActor
    static func testOverseasLoopAndLifecycleRegression() async throws {
        // Pure unit guards: downloading-phase oscillation must trip loop detector (previously missed).
        var dlOscillator = DownloadLoopGuard.ProgressLoopDetector()
        var dlTripped = false
        for value in [7.0, 19, 17, 0, 12, 7, 10, 23, 4] {
            if dlOscillator.observe(percent: value, decrypting: false, downloading: true, threshold: 2) {
                dlTripped = true
            }
        }
        precondition(dlTripped && dlOscillator.resets >= 2)

        // Healthy downloading -> decrypting phase transition must NEVER trip loop detector.
        var phaseTransition = DownloadLoopGuard.ProgressLoopDetector()
        for (pct, dl, dec) in [(0.0, true, false), (45.0, true, false), (88.0, true, false),
                               (0.0, false, true), (50.0, false, true), (100.0, false, true)] {
            precondition(!phaseTransition.observe(percent: pct, decrypting: dec, downloading: dl, threshold: 2))
        }

        // Sanitized error extraction must never leak secrets and must NOT misclassify
        // Track N of M headers or numeric song titles (e.g. 500 Miles, Room 404, 500-track playlists).
        let secretLine = "ERROR media-user-token=SUPER_SECRET_TOKEN_12345 403 Forbidden"
        let extractedSecret = DownloadLoopGuard.extractSanitizedError(from: secretLine)
        precondition(extractedSecret != nil && !extractedSecret!.reason.contains("SUPER_SECRET_TOKEN_12345"))
        precondition(DownloadLoopGuard.extractSanitizedError(from: "Track 1 of 500: 500 Miles") == nil)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "Track 12 of 404: Room 404") == nil)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "Track 3 of 12: 403 Forbidden Love") == nil)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "Saving 01. 500 Miles.m4a") == nil)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "Saving 02. Room 404.m4a") == nil)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "WARN RESTY HTTP 403 Forbidden")?.isPermanentSkip == false)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "HTTP/1.1 500 Internal Server Error")?.reason.contains("HTTP 500") == true)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "request failed with status=404")?.reason.contains("HTTP 404") == true)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "error code 429 rate limited")?.reason.contains("HTTP 429") == true)
        precondition(DownloadLoopGuard.extractSanitizedError(from: "Track not available in au")?.isPermanentSkip == true)

        // 12-track album stuck in 0% -> 8% decryption loop must also trip stop-loss.
        var albumMuxLoop = DownloadLoopGuard.ProgressLoopDetector()
        var albumMuxTripped = false
        for value in [0.0, 8, 0, 8, 0, 8, 0] {
            if albumMuxLoop.observe(percent: value, decrypting: true, downloading: false, threshold: 3) {
                albumMuxTripped = true
            }
        }
        precondition(albumMuxTripped && albumMuxLoop.resets >= 3)

        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeV99Regression-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }

        func waitUntilIdle(_ model: BridgeModel, timeoutSeconds: Double = 10) async -> Bool {
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if !model.busy { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return !model.busy
        }

        func makeEnvironment(_ label: String, scriptBody: String) throws -> (root: URL, components: URL, prefs: UserDefaults, suite: String) {
            let envRoot = base.appendingPathComponent(label + "-root", isDirectory: true)
            let envComp = base.appendingPathComponent(label + "-comp", isDirectory: true)
            try manager.createDirectory(at: envRoot, withIntermediateDirectories: true)
            try manager.createDirectory(at: envComp, withIntermediateDirectories: true)
            let mockAmdl = envComp.appendingPathComponent("amdl")
            try ("#!/bin/sh\nset -eu\n" + scriptBody + "\n").write(to: mockAmdl, atomically: true, encoding: .utf8)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockAmdl.path)
            let suite = "MusicBridgeV99.\(label).\(UUID().uuidString)"
            let prefs = UserDefaults(suiteName: suite)!
            prefs.set("au", forKey: "appleAccountStorefront")
            return (envRoot, envComp, prefs, suite)
        }

        // Scenario 1: Overseas (AU) API failure + oscillating download progress + cover.tmp-* residue + log persistence
        do {
            let env = try makeEnvironment("au-api-loop", scriptBody: """
            mkdir -p "AM-DL downloads/ICONIC - Single"
            printf "fake-cover" > "AM-DL downloads/ICONIC - Single/cover.jpg"
            printf "partial-tmp" > "AM-DL downloads/ICONIC - Single/cover.tmp-1269792031"
            echo "Track 1 of 11: ICONIC"
            echo "WARN RESTY HTTP 403 Forbidden for au license"
            i=0
            while [ $i -lt 40 ]; do
              echo "Downloading... 7%"
              echo "Downloading... 19%"
              echo "Downloading... 17%"
              echo "Downloading... 0%"
              echo "Downloading... 12%"
              echo "Downloading... 7%"
              echo "Downloading... 10%"
              echo "Downloading... 23%"
              echo "Downloading... 0%"
              sleep 0.05
              i=$((i + 1))
            done
            """)
            defer { env.prefs.removePersistentDomain(forName: env.suite) }
            let runner = DownloaderRunner(statusProbe: { _, cb in cb(.success(())) })
            let model = BridgeModel(root: env.root, preferences: env.prefs, deviceProvider: { [] },
                                    monitorDevices: false, componentsRoot: env.components, runner: runner)
            model.source = "https://music.apple.com/au/playlist/iconic/pl.u-au123"
            model.startOrStop()
            let settled1 = await waitUntilIdle(model, timeoutSeconds: 8)
            precondition(settled1, "AU download loop was not terminated promptly")
            precondition(model.failed, "AU failed download must end in failed state")
            precondition(model.taskDetail.contains("401/403") || model.taskDetail.contains("授权") || model.taskDetail.contains("回退"),
                         "Failure detail missing root cause: \(model.taskDetail)")
            let albumDir = env.root.appendingPathComponent("AM-DL downloads/ICONIC - Single", isDirectory: true)
            precondition(manager.fileExists(atPath: albumDir.appendingPathComponent("cover.jpg").path), "cover.jpg should be kept")
            precondition(!manager.fileExists(atPath: albumDir.appendingPathComponent("cover.tmp-1269792031").path), "cover.tmp-* must be cleaned up")
            let joinedLogs = model.logs.joined(separator: "\n")
            precondition(joinedLogs.contains("开始下载") && joinedLogs.contains("下载轮回止损") && joinedLogs.contains("下载终局"),
                         "Logs missing download lifecycle events: \(joinedLogs)")
            precondition(joinedLogs.contains("cover.tmp-1269792031"), "Logs should record temporary file cleanup")
            model.shutdown()

            // Verify persisted logs survive app restart
            let restarted = BridgeModel(root: env.root, preferences: env.prefs, deviceProvider: { [] },
                                        monitorDevices: false, componentsRoot: env.components)
            defer { restarted.shutdown() }
            let restartedLogs = restarted.logs.joined(separator: "\n")
            precondition(restartedLogs.contains("—— 以上为上次运行记录 ——") && restartedLogs.contains("下载轮回止损"),
                         "Persisted logs did not survive restart: \(restartedLogs)")
        }

        // Scenario 2: Decryption/muxing failure + corrupt 754-byte m4a shell + *.tmp-* residue
        do {
            let env = try makeEnvironment("mux-fail", scriptBody: """
            mkdir -p "AM-DL downloads/MuxFail"
            dd if=/dev/zero of="AM-DL downloads/MuxFail/01. Broken.m4a" bs=754 count=1 2>/dev/null
            printf "tmp-mux" > "AM-DL downloads/MuxFail/track.tmp-9988"
            echo "Track 1 of 1: Broken"
            echo "Downloading... 50%"
            echo "Downloading... 100%"
            echo "Decrypting... 15%"
            echo "detected alac error while muxing"
            echo "Decrypting... 0%"
            echo "Decrypting... 18%"
            echo "Decrypting... 0%"
            echo "Decrypting... 20%"
            echo "Decrypting... 0%"
            sleep 2
            """)
            defer { env.prefs.removePersistentDomain(forName: env.suite) }
            let runner = DownloaderRunner(statusProbe: { _, cb in cb(.success(())) })
            let model = BridgeModel(root: env.root, preferences: env.prefs, deviceProvider: { [] },
                                    monitorDevices: false, componentsRoot: env.components, runner: runner)
            defer { model.shutdown() }
            model.source = "https://music.apple.com/au/song/broken/123456789"
            model.startOrStop()
            let settled2 = await waitUntilIdle(model, timeoutSeconds: 8)
            precondition(settled2, "Muxing failure loop did not terminate")
            precondition(model.failed, "Muxing failure must end in failed state")
            precondition(model.taskDetail.contains("封装") || model.taskDetail.contains("解密") || model.taskDetail.contains("ALAC"),
                         "Muxing failure detail missing reason: \(model.taskDetail)")
            let muxDir = env.root.appendingPathComponent("AM-DL downloads/MuxFail", isDirectory: true)
            precondition(!manager.fileExists(atPath: muxDir.appendingPathComponent("01. Broken.m4a").path), "Corrupt 754-byte m4a must be removed")
            precondition(!manager.fileExists(atPath: muxDir.appendingPathComponent("track.tmp-9988").path), "Temporary mux artifact must be removed")
        }

        // Scenario 3: Normal healthy download (44.1kHz ALAC .m4a lands on disk cleanly)
        do {
            let validM4A = base.appendingPathComponent("valid-44k.m4a")
            let ffmpegPath = (try? NativeAudioTools.tool("ffmpeg").path) ?? "/opt/homebrew/bin/ffmpeg"
            let gen = Process()
            gen.executableURL = URL(fileURLWithPath: ffmpegPath)
            gen.arguments = ["-nostdin", "-y", "-v", "error", "-f", "lavfi", "-i", "anoisesrc=r=44100:c=pink:d=1.2",
                             "-ac", "2", "-c:a", "alac", validM4A.path]
            gen.standardInput = FileHandle.nullDevice
            gen.standardError = FileHandle.nullDevice
            try gen.run()
            gen.waitUntilExit()
            precondition(gen.terminationStatus == 0 && BridgeModel.isValidAudioFile(validM4A), "Failed to synthesize valid ALAC fixture")

            let env = try makeEnvironment("healthy-dl", scriptBody: """
            mkdir -p "AM-DL downloads/ICONIC - Single"
            printf "good-cover" > "AM-DL downloads/ICONIC - Single/cover.jpg"
            echo "Track 1 of 500: 500 Miles"
            echo "Downloading... 25%"
            echo "Downloading... 75%"
            echo "Downloading... 100%"
            echo "Decrypting... 40%"
            echo "Decrypting... 100%"
            cp "\(validM4A.path)" "AM-DL downloads/ICONIC - Single/01. ICONIC.m4a"
            """)
            defer { env.prefs.removePersistentDomain(forName: env.suite) }
            let runner = DownloaderRunner(statusProbe: { _, cb in cb(.success(())) })
            let model = BridgeModel(root: env.root, preferences: env.prefs, deviceProvider: { [] },
                                    monitorDevices: false, componentsRoot: env.components, runner: runner)
            defer { model.shutdown() }
            model.source = "https://music.apple.com/au/song/iconic/987654321"
            model.startOrStop()
            let settled3 = await waitUntilIdle(model, timeoutSeconds: 10)
            precondition(settled3, "Healthy download did not complete")
            precondition(!model.failed && model.completed == 1, "Healthy download should succeed with 1 completed track")
            let albumDir = env.root.appendingPathComponent("AM-DL downloads/ICONIC - Single", isDirectory: true)
            let savedAudio = albumDir.appendingPathComponent("01. ICONIC.m4a")
            precondition(manager.fileExists(atPath: savedAudio.path) && BridgeModel.isValidAudioFile(savedAudio), "Valid audio must land on disk")
            let dirItems = (try? manager.contentsOfDirectory(at: albumDir, includingPropertiesForKeys: nil)) ?? []
            precondition(dirItems.allSatisfy { !DownloadLoopGuard.isTemporaryDownloadArtifact($0) }, "No temporary artifacts may remain")
            let joinedLogs = model.logs.joined(separator: "\n")
            precondition(joinedLogs.contains("开始下载") && joinedLogs.contains("下载终局[完成]"), "Logs must record start and completion")
        }

        print("PASS: v9.9 overseas API loop guard, mux failure guard, tmp cleanup, log persistence, and healthy download regression")
    }

    /// v10.0 regression suite covering all four approved improvements:
    /// 1) Sub-endpoint + real status code in sanitized error logs (zero secret leakage)
    /// 2) Installed component pack version self-check (components-6)
    /// 3) config.yaml proxy passthrough to wrapper-lite (and unchanged no-proxy path)
    /// 4) Real track title capture on the line after `Track N of M: songs` (with safe fallback)
    @MainActor
    static func testV100FourImprovementsRegression() async throws {
        // 1) Sub-endpoint + real status code + secret redaction
        let key500 = DownloadLoopGuard.extractSanitizedError(from: "lite-server /key returned HTTP 500 Internal Server Error")
        precondition(key500?.reason.contains("HTTP 500 @ /key") == true, "Missing HTTP 500 @ /key: \(String(describing: key500))")
        let m3u8502 = DownloadLoopGuard.extractSanitizedError(from: "lite-server /m3u8 returned code=502 Bad Gateway")
        precondition(m3u8502?.reason.contains("HTTP 502 @ /m3u8") == true, "Missing HTTP 502 @ /m3u8: \(String(describing: m3u8502))")
        let lic403 = DownloadLoopGuard.extractSanitizedError(from: "lite-server /license returned status=403 Forbidden")
        precondition(lic403?.reason.contains("HTTP 403 @ /license") == true, "Missing HTTP 403 @ /license: \(String(describing: lic403))")
        let secretKey = DownloadLoopGuard.extractSanitizedError(from: "ERROR /key media-user-token=TOP_SECRET_XYZ 500")
        precondition(secretKey?.reason.contains("@ /key") == true && secretKey?.reason.contains("TOP_SECRET_XYZ") == false)

        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeV100-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }

        // 2) Component version self-check
        let compDir = base.appendingPathComponent("comp", isDirectory: true)
        try manager.createDirectory(at: compDir, withIntermediateDirectories: true)
        let missingMarker = BridgeModel.checkComponentVersion(in: compDir)
        precondition(missingMarker.installed == nil && missingMarker.outdated == true)
        try "components-5\n".write(to: BridgeModel.componentVersionFile(in: compDir), atomically: true, encoding: .utf8)
        let staleMarker = BridgeModel.checkComponentVersion(in: compDir)
        precondition(staleMarker.installed == "components-5" && staleMarker.outdated == true)
        try (BridgeModel.expectedComponentPackVersion + "\n").write(to: BridgeModel.componentVersionFile(in: compDir), atomically: true, encoding: .utf8)
        let freshMarker = BridgeModel.checkComponentVersion(in: compDir)
        precondition(freshMarker.installed == "components-6" && freshMarker.outdated == false)

        // 3) Proxy config parsing, loopback->SLIRP rewrite, credential stripping, and launch spec
        precondition(DownloadLoopGuard.configProxy(from: "proxy: \"\"\n") == nil)
        precondition(DownloadLoopGuard.configProxy(from: "proxy: \"http://127.0.0.1:7890\"\n") == "http://127.0.0.1:7890")
        precondition(DownloadLoopGuard.guestProxyURL(from: "http://127.0.0.1:7890") == "http://10.0.2.2:7890")
        precondition(DownloadLoopGuard.guestProxyURL(from: "socks5://localhost:1080") == "socks5://10.0.2.2:1080")
        precondition(DownloadLoopGuard.guestProxyURL(from: "http://192.168.1.5:7890") == "http://192.168.1.5:7890")
        let safeProxy = DownloadLoopGuard.sanitizedProxySummary("http://alice:s3cr3t@127.0.0.1:7890")
        precondition(safeProxy == "http://127.0.0.1:7890" && !safeProxy.contains("s3cr3t"))

        let wrapDir = base.appendingPathComponent("wrapper", isDirectory: true)
        try manager.createDirectory(at: wrapDir, withIntermediateDirectories: true)
        let startScript = wrapDir.appendingPathComponent("start-local.sh")
        try "#!/bin/zsh\n".write(to: startScript, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: startScript.path)
        let noProxySpec = DownloaderRunner.wrapperLaunchSpec(launcherPath: startScript.path, proxy: nil)
        precondition(noProxySpec.executable == "/bin/zsh" && noProxySpec.arguments == [startScript.path])
        let fallbackProxySpec = DownloaderRunner.wrapperLaunchSpec(launcherPath: startScript.path, proxy: "http://192.168.1.5:7890")
        precondition(fallbackProxySpec.executable == "/bin/zsh" && fallbackProxySpec.arguments == [startScript.path, "--proxy", "http://192.168.1.5:7890"])
        let fakeQemu = wrapDir.appendingPathComponent("wrapper-lite-qemu")
        try "#!/bin/sh\n".write(to: fakeQemu, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeQemu.path)
        let qemuProxySpec = DownloaderRunner.wrapperLaunchSpec(launcherPath: startScript.path, proxy: "http://127.0.0.1:7890")
        precondition(qemuProxySpec.executable == fakeQemu.path && qemuProxySpec.arguments == ["--accel", "tcg", "--proxy", "http://10.0.2.2:7890"])

        // 4) Real track title capture (unit + end-to-end mock amdl)
        precondition(DownloadLoopGuard.extractTrackTitleCandidate(from: "09. Iconic (feat. Chance The Rapper & Mike Tyson)") == "Iconic (feat. Chance The Rapper & Mike Tyson)")
        precondition(DownloadLoopGuard.extractTrackTitleCandidate(from: "01. 09") == "09")
        precondition(DownloadLoopGuard.extractTrackTitleCandidate(from: "16-bit / 44100 Hz") == nil)
        precondition(DownloadLoopGuard.extractTrackTitleCandidate(from: "Decrypting... 10%") == nil)
        precondition(DownloadLoopGuard.extractTrackTitleCandidate(from: "lite-server /key returned HTTP 500") == nil)
        precondition(DownloadLoopGuard.extractTrackTitleCandidate(from: "songs") == nil)

        let envRoot = base.appendingPathComponent("title-root", isDirectory: true)
        let envComp = base.appendingPathComponent("title-comp", isDirectory: true)
        try manager.createDirectory(at: envRoot, withIntermediateDirectories: true)
        try manager.createDirectory(at: envComp, withIntermediateDirectories: true)
        let mockAmdl = envComp.appendingPathComponent("amdl")
        let script = """
        #!/bin/sh
        echo "Track 1 of 2: songs"
        echo "01. Iconic (Live)"
        echo "24-bit / 48000 Hz"
        echo "lite-server /key returned HTTP 500 Internal Server Error"
        echo "Decryption failed"
        echo "Track 2 of 2: songs"
        echo "lite-server /m3u8 returned HTTP 502 Bad Gateway"
        exit 1
        """
        try script.write(to: mockAmdl, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockAmdl.path)
        let suite = "MusicBridgeV100.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set("au", forKey: "appleAccountStorefront")
        let runner = DownloaderRunner(statusProbe: { _, cb in cb(.success(())) })
        let model = BridgeModel(root: envRoot, preferences: prefs, deviceProvider: { [] },
                                monitorDevices: false, componentsRoot: envComp, runner: runner)
        defer { model.shutdown() }
        model.source = "https://music.apple.com/au/album/test/6851317781"
        model.startOrStop()
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && model.busy {
            try? await Task.sleep(for: .milliseconds(50))
        }
        precondition(!model.busy && model.failed)
        let entries = model.currentJob?.entries ?? []
        precondition(entries.count == 2, "Expected 2 album entries, got \(entries.count)")
        precondition(entries[0].title == "Iconic (Live)", "Expected real title for track 1, got \(entries[0].title)")
        precondition(entries[1].title == "第 2 首", "Expected safe fallback title for track 2, got \(entries[1].title)")
        let joinedLogs = model.logs.joined(separator: "\n")
        precondition(joinedLogs.contains("识别曲名 [1/2]：Iconic (Live)"), "Logs missing captured real track title: \(joinedLogs)")
        precondition(joinedLogs.contains("HTTP 500 @ /key"), "Logs missing HTTP 500 @ /key: \(joinedLogs)")
        precondition(joinedLogs.contains("HTTP 502 @ /m3u8"), "Logs missing HTTP 502 @ /m3u8: \(joinedLogs)")

        print("PASS: v10.0 sub-endpoint+status logs, component version self-check, proxy passthrough, and real track title capture")
    }

    /// v10.1 regression suite:
    /// 1) Component pack containing only `podkit-arm64` (no plain `podkit`) installs to
    ///    `work/native-tools/podkit-0.6.0/podkit` with 0755 and is resolved by NativeIPodImporter.
    /// 2) `podkit-x64` architecture match, plain `podkit` fallback (ignoring a `podkit/` directory),
    ///    and explicit failure (never silent skip) when no podkit binary exists in the pack.
    /// 3) Integrity check flags missing podkit even when `.component-pack-version` matches `components-6`.
    static func testV101PodkitInstallAndIntegrityRegression() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeV101-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }

        // Case 1: Pack with ONLY podkit-arm64 (exact components-6 layout on Apple Silicon)
        let extractedArm = base.appendingPathComponent("extracted-arm", isDirectory: true)
        let appSupport = base.appendingPathComponent("AppSupport", isDirectory: true)
        let compRoot = appSupport.appendingPathComponent("MusicBridge", isDirectory: true)
        try manager.createDirectory(at: extractedArm, withIntermediateDirectories: true)
        try manager.createDirectory(at: compRoot, withIntermediateDirectories: true)
        let armSrc = extractedArm.appendingPathComponent("podkit-arm64")
        try "#!/bin/sh\necho 0.6.0\n".write(to: armSrc, atomically: true, encoding: .utf8)
        let installedArm = try BridgeModel.installPodkit(from: extractedArm, into: compRoot, archName: "podkit-arm64")
        let expectedPath = compRoot.appendingPathComponent("work/native-tools/podkit-0.6.0/podkit").path
        precondition(installedArm.path == expectedPath, "Unexpected podkit install path: \(installedArm.path)")
        precondition(manager.isExecutableFile(atPath: expectedPath), "Installed podkit must be executable (0755)")
        let resolved = NativeIPodImporter.resolveEngineURL(
            root: base.appendingPathComponent("UserHomeMusicBridge", isDirectory: true),
            appSupportDirectory: appSupport,
            bundleResourceURL: nil
        )
        precondition(resolved?.path == expectedPath, "NativeIPodImporter failed to resolve installed podkit: \(String(describing: resolved))")

        // Case 2: Pack with ONLY podkit-x64 + a decoy `podkit/` directory
        let extractedX64 = base.appendingPathComponent("extracted-x64", isDirectory: true)
        let compRootX64 = base.appendingPathComponent("comp-x64", isDirectory: true)
        try manager.createDirectory(at: extractedX64.appendingPathComponent("podkit", isDirectory: true), withIntermediateDirectories: true)
        try manager.createDirectory(at: compRootX64, withIntermediateDirectories: true)
        try "#!/bin/sh\necho 0.6.0\n".write(to: extractedX64.appendingPathComponent("podkit-x64"), atomically: true, encoding: .utf8)
        let installedX64 = try BridgeModel.installPodkit(from: extractedX64, into: compRootX64, archName: "podkit-x64")
        precondition(manager.isExecutableFile(atPath: installedX64.path))

        // Case 3: Pack missing podkit entirely MUST throw explicitly (never silent skip)
        let extractedEmpty = base.appendingPathComponent("extracted-empty", isDirectory: true)
        try manager.createDirectory(at: extractedEmpty, withIntermediateDirectories: true)
        var threwMissing = false
        do {
            _ = try BridgeModel.installPodkit(from: extractedEmpty, into: compRoot, archName: "podkit-arm64")
        } catch {
            threwMissing = error.localizedDescription.contains("podkit-arm64")
        }
        precondition(threwMissing, "installPodkit must throw explicitly when podkit is missing from pack")

        // Case 4: Component integrity check flags missing podkit even when version marker is components-6
        try (BridgeModel.expectedComponentPackVersion + "\n")
            .write(to: BridgeModel.componentVersionFile(in: compRoot), atomically: true, encoding: .utf8)
        let missingPodkitIntegrity = BridgeModel.checkComponentIntegrity(componentsRoot: compRoot, podkitInstalled: false)
        precondition(missingPodkitIntegrity.installed == "components-6"
                     && missingPodkitIntegrity.podkitMissing == true
                     && missingPodkitIntegrity.outdated == true)
        let healthyIntegrity = BridgeModel.checkComponentIntegrity(componentsRoot: compRoot, podkitInstalled: true)
        precondition(healthyIntegrity.installed == "components-6"
                     && healthyIntegrity.podkitMissing == false
                     && healthyIntegrity.outdated == false)

        print("PASS: v10.1 podkit-arm64/x64 architecture install, explicit missing-binary failure, and podkit integrity self-check")
    }

    /// v10.2 regression suite:
    /// 1) Active `.login-session.active` lock blocks background wrapper startup
    /// 2) Failed login script (`status=failed`) never reports success
    /// 3) Unchanged `data.img` fingerprint never reports completion even when `/status` is ready
    /// 4) All-three-pass (ok script + updated data.img + ready status with region) succeeds
    /// 5) Consecutive HTTP 500 @ /key or /lyrics triggers re-login guidance
    /// 6) `purgeLoginSessionFiles` clears login disk/markers while preserving music library & config
    @MainActor
    static func testV102LoginRaceAndFalseSessionRegression() async throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeV102-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }

        let wrapperDir = base.appendingPathComponent("wrapper", isDirectory: true)
        let qemuDir = wrapperDir.appendingPathComponent("qemu", isDirectory: true)
        try manager.createDirectory(at: qemuDir, withIntermediateDirectories: true)

        // 1) Active login lock blocks background wrapper startup
        precondition(BridgeModel.canStartBackgroundWrapper(in: wrapperDir) == true)
        let activeFile = BridgeModel.loginSessionActiveFile(in: wrapperDir)
        try "1700000000\n".write(to: activeFile, atomically: true, encoding: .utf8)
        precondition(BridgeModel.canStartBackgroundWrapper(in: wrapperDir) == false,
                     "Background wrapper must NOT start while .login-session.active is present")
        try manager.removeItem(at: activeFile)
        precondition(BridgeModel.canStartBackgroundWrapper(in: wrapperDir) == true)

        // 2) Script failure must never report success even if data.img changed and /status is ready
        let dataImg = qemuDir.appendingPathComponent("data.img")
        try Data("old-disk-content".utf8).write(to: dataImg)
        let beforeFP = BridgeModel.dataDiskFingerprint(at: dataImg)
        precondition(beforeFP != nil)
        try Data("new-disk-content-updated".utf8).write(to: dataImg)
        let afterFP = BridgeModel.dataDiskFingerprint(at: dataImg)
        precondition(afterFP != nil && afterFP != beforeFP)

        let failedScript = BridgeModel.evaluateLoginOutcome(
            scriptResult: "status=failed\nreason=二次验证超时（超过 60 秒未输入验证码）\n",
            beforeFingerprint: beforeFP,
            afterFingerprint: afterFP,
            statusReady: true,
            regions: ["us"]
        )
        if case .failure(.scriptFailed(let msg)) = failedScript {
            precondition(msg.contains("二次验证超时"))
        } else {
            preconditionFailure("Failed login script must not succeed: \(failedScript)")
        }

        // 3) Unchanged data.img must never report completion even if /status returns code==0 + regions
        let unchangedDisk = BridgeModel.evaluateLoginOutcome(
            scriptResult: "status=ok\n",
            beforeFingerprint: beforeFP,
            afterFingerprint: beforeFP,
            statusReady: true,
            regions: ["us"]
        )
        precondition(unchangedDisk == .failure(.dataDiskUnchanged),
                     "Unchanged data.img must fail verification: \(unchangedDisk)")

        // Missing region must also fail
        let missingRegion = BridgeModel.evaluateLoginOutcome(
            scriptResult: "status=ok\n",
            beforeFingerprint: beforeFP,
            afterFingerprint: afterFP,
            statusReady: true,
            regions: []
        )
        precondition(missingRegion == .failure(.missingRegion))

        // 4) All three checks passing succeeds with lowercase storefront
        let okOutcome = BridgeModel.evaluateLoginOutcome(
            scriptResult: "status=ok\n",
            beforeFingerprint: beforeFP,
            afterFingerprint: afterFP,
            statusReady: true,
            regions: ["US"]
        )
        precondition(okOutcome == .success("us"), "Expected valid US login outcome: \(okOutcome)")

        // 5) Consecutive HTTP 500 @ /key or /lyrics surfaces re-login guidance
        let envRoot = base.appendingPathComponent("relogin-root", isDirectory: true)
        let envComp = base.appendingPathComponent("relogin-comp", isDirectory: true)
        try manager.createDirectory(at: envRoot, withIntermediateDirectories: true)
        try manager.createDirectory(at: envComp, withIntermediateDirectories: true)
        let mockAmdl = envComp.appendingPathComponent("amdl")
        let mockScript = """
        #!/bin/sh
        echo "Track 1 of 2: songs"
        echo "01. First Track"
        echo "lite-server /lyrics returned HTTP 500 Internal Server Error"
        echo "lite-server /key returned HTTP 500 Internal Server Error"
        echo "Decryption failed"
        exit 1
        """
        try mockScript.write(to: mockAmdl, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockAmdl.path)
        let suite = "MusicBridgeV102.\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set("au", forKey: "appleAccountStorefront")
        let runner = DownloaderRunner(statusProbe: { _, cb in cb(.success(())) })
        let model = BridgeModel(root: envRoot, preferences: prefs, deviceProvider: { [] },
                                monitorDevices: false, componentsRoot: envComp, runner: runner)
        defer { model.shutdown() }
        model.source = "https://music.apple.com/au/album/test/6851317781"
        model.startOrStop()
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && model.busy {
            try? await Task.sleep(for: .milliseconds(50))
        }
        precondition(!model.busy && model.failed)
        let logsText = model.logs.joined(separator: "\n")
        precondition(logsText.contains("登录会话可能已失效") && logsText.contains("重新登录"),
                     "Consecutive /lyrics + /key 500 must prompt re-login: \(logsText)")
        precondition(model.appleLoginNote?.contains("登录会话可能已失效") == true,
                     "appleLoginNote should carry re-login guidance: \(String(describing: model.appleLoginNote))")

        // 6) purgeLoginSessionFiles clears login disk & markers without touching library/config
        let musicDir = base.appendingPathComponent("AM-DL downloads", isDirectory: true)
        try manager.createDirectory(at: musicDir, withIntermediateDirectories: true)
        let songFile = musicDir.appendingPathComponent("keep.m4a")
        let cfgFile = base.appendingPathComponent("config.yaml")
        try Data("audio".utf8).write(to: songFile)
        try "storefront: \"us\"\n".write(to: cfgFile, atomically: true, encoding: .utf8)
        try "status=ok\n".write(to: BridgeModel.loginSessionResultFile(in: wrapperDir), atomically: true, encoding: .utf8)
        BridgeModel.purgeLoginSessionFiles(in: wrapperDir)
        precondition(!manager.fileExists(atPath: dataImg.path))
        precondition(!manager.fileExists(atPath: BridgeModel.loginSessionResultFile(in: wrapperDir).path))
        precondition(manager.fileExists(atPath: songFile.path) && manager.fileExists(atPath: cfgFile.path),
                     "purgeLoginSessionFiles must never touch user library or config.yaml")

        print("PASS: v10.2 login lock guard, script/disk/status triple verification, consecutive 500 relogin hint, and safe logout purge")
    }

    /// v10.3 regression suite:
    /// 1) podkit subprocess PATH prepends `<AppSupport>/MusicBridge/bin`
    /// 2) `FFmpeg not available: ffmpeg not found` translates to actionable Chinese guidance
    /// 3) `installFFmpeg` lands executable binary at `<componentsRoot>/bin/ffmpeg` (0755) and throws when missing
    /// 4) `ffmpegPackSpec` pins release `ffmpeg-1` URLs and valid 64-hex SHA-256 digests for arm64 & x64
    static func testV103FFmpegPackAndPathRegression() throws {
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent("MusicBridgeV103-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: base, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: base) }

        // 1) PATH prepends AppSupport/MusicBridge/bin
        let fakeAppSupport = base.appendingPathComponent("AppSupport", isDirectory: true)
        let expectedBin = fakeAppSupport.appendingPathComponent("MusicBridge/bin").path
        let pathValue = NativeIPodImporter.engineEnvironmentPATH(appSupportDirectory: fakeAppSupport, resolvedFFmpegURL: nil)
        let segments = pathValue.split(separator: ":").map(String.init)
        precondition(segments.first == expectedBin, "podkit PATH must prepend AppSupport/MusicBridge/bin: \(pathValue)")
        precondition(segments.contains("/opt/homebrew/bin") && segments.contains("/usr/bin"))

        // 2) Friendly Chinese error translation for FFmpeg not available
        let translated = NativeIPodImporter.friendlyEngineError(from: "FFmpeg not available: ffmpeg not found")
        precondition(translated?.contains("设置 → 组件与服务") == true && translated?.contains("一键安装 ffmpeg") == true,
                     "Missing Chinese FFmpeg guidance: \(String(describing: translated))")
        precondition(NativeIPodImporter.friendlyEngineError(from: "some unrelated error") == nil)

        // 3) installFFmpeg lands at componentsRoot/bin/ffmpeg with 0755 & throws when missing
        let extracted = base.appendingPathComponent("extracted", isDirectory: true)
        let compRoot = fakeAppSupport.appendingPathComponent("MusicBridge", isDirectory: true)
        try manager.createDirectory(at: extracted, withIntermediateDirectories: true)
        try manager.createDirectory(at: compRoot, withIntermediateDirectories: true)
        try "#!/bin/sh\necho ffmpeg\n".write(to: extracted.appendingPathComponent("ffmpeg"), atomically: true, encoding: .utf8)
        try "GPLv3".write(to: extracted.appendingPathComponent("LICENSE"), atomically: true, encoding: .utf8)
        let installed = try BridgeModel.installFFmpeg(from: extracted, into: compRoot)
        precondition(installed.path == compRoot.appendingPathComponent("bin/ffmpeg").path)
        precondition(manager.isExecutableFile(atPath: installed.path), "Installed ffmpeg must be executable (0755)")
        precondition(manager.fileExists(atPath: compRoot.appendingPathComponent("bin/ffmpeg.LICENSE").path))

        let emptyDir = base.appendingPathComponent("empty", isDirectory: true)
        try manager.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        var threwMissing = false
        do {
            _ = try BridgeModel.installFFmpeg(from: emptyDir, into: compRoot)
        } catch {
            threwMissing = error.localizedDescription.contains("ffmpeg")
        }
        precondition(threwMissing, "installFFmpeg must throw explicitly when binary is missing")

        // 4) Pinned arm64 & x64 ffmpeg-1 specs have valid 64-hex SHA-256 digests
        for arch in ["arm64", "x64"] {
            let spec = BridgeModel.ffmpegPackSpec(forArch: arch)
            precondition(spec.url.absoluteString.contains("/releases/download/ffmpeg-1/ffmpeg-\(arch).zip"))
            precondition(spec.sha256.count == 64 && spec.sha256.allSatisfy({ $0.isHexDigit }))
        }

        print("PASS: v10.3 podkit PATH prepends AppSupport/bin, FFmpeg error Chinese guidance, and standalone ffmpeg-1 install verification")
    }
}
