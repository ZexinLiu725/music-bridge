import Foundation

/// Owns the two local processes used by the macOS front end.
///
/// The wrapper is deliberately treated as a readiness dependency. A 200 from
/// `/status` is not enough: wrapper-lite returns an envelope and `code == 0`
/// is the success signal. Keeping that check here prevents the UI from
/// starting amdl and then presenting a misleading download failure.
final class DownloaderRunner: NSObject {
    typealias StatusProbe = (URL, @escaping (Result<Void, Error>) -> Void) -> Void
    var onOutput: ((String) -> Void)?
    var onStarted: (() -> Void)?
    var onFinished: ((Int32) -> Void)?

    private var process: Process?
    private var wrapperProcess: Process?
    private var generation = UUID()
    private let ioQueue = DispatchQueue(label: "cn.unmeta.musicbridge.downloader-io")
    private let statusProbe: StatusProbe?

    init(statusProbe: StatusProbe? = nil) {
        self.statusProbe = statusProbe
        super.init()
    }

    func start(binaryPath: String,
               workingDirectory: String,
               urls: [String],
               wrapperLauncherPath: String?,
               wrapperURL: URL,
               quality: AudioQuality,
               batchFolder: String? = nil,
               completion: @escaping (Result<Void, Error>) -> Void) {
        stopDownloader()
        generation = UUID()

        let binaryURL = URL(fileURLWithPath: binaryPath)
        let directoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        guard FileManager.default.isExecutableFile(atPath: binaryURL.path) else {
            complete(completion, with: .failure(RunnerError.invalidBinary(binaryPath)))
            return
        }
        guard FileManager.default.fileExists(atPath: directoryURL.appendingPathComponent("config.yaml").path) else {
            complete(completion, with: .failure(RunnerError.missingConfig(directoryURL.path)))
            return
        }

        let launchDownloader = { [weak self] in
            guard let self else { return }
            self.launchDownloader(binaryURL: binaryURL,
                                  directoryURL: directoryURL,
                                  urls: urls,
                                  wrapperURL: wrapperURL,
                                  quality: quality,
                                  batchFolder: batchFolder,
                                  completion: completion)
        }

        waitForWrapper(orStartAt: wrapperLauncherPath,
                       wrapperURL: wrapperURL,
                       then: launchDownloader,
                       failure: { [weak self] error in
                           self?.complete(completion, with: .failure(error))
                       })
    }

    private func launchDownloader(binaryURL: URL,
                                  directoryURL: URL,
                                  urls: [String],
                                  wrapperURL: URL,
                                  quality: AudioQuality,
                                  batchFolder: String?,
                                  completion: @escaping (Result<Void, Error>) -> Void) {
        let process = Process()
        process.executableURL = binaryURL
        process.currentDirectoryURL = directoryURL
        var env = ProcessInfo.processInfo.environment
        let extraPaths = [binaryURL.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = (extraPaths + [existingPath]).filter { !$0.isEmpty }.joined(separator: ":")
        process.environment = env
        // Use the exact endpoint that passed the readiness check. This keeps
        // amdl from silently reading a different lite-server from config.yaml.
        // Keep the argument list aligned with the installed amdl build. The
        // current binary already returns a non-zero exit status on failure;
        // older builds accepted --exit-on-error, but current amdl rejects it
        // before it can inspect the playlist URL.
        process.arguments = Self.arguments(urls: urls, wrapperURL: wrapperURL, quality: quality, batchFolder: batchFolder)

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        attachOutput(pipe, prefix: nil)

        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                guard let self else { return }
                // stopDownloader() clears this reference before terminating a
                // user-stopped process, so an intentional stop does not look
                // like a failed download in the UI.
                guard self.process === process else { return }
                self.process = nil
                self.onFinished?(process.terminationStatus)
            }
        }

        do {
            try process.run()
            self.process = process
            DispatchQueue.main.async { [weak self] in
                guard self?.process === process else { return }
                self?.onStarted?()
            }
            complete(completion, with: .success(()))
        } catch {
            complete(completion, with: .failure(RunnerError.launchFailed(error.localizedDescription)))
        }
    }

    static func arguments(urls: [String], wrapperURL: URL, quality: AudioQuality, batchFolder: String? = nil) -> [String] {
        var arguments = ["--lite-server", wrapperURL.absoluteString, "--alac-max", String(quality.maximumSampleRate), "--json"]
        // When a playlist was resolved into individual songs (e.g. a NetEase
        // playlist), amdl would otherwise file each song under its own
        // artist/album folders. --save-subfolder makes the batch land flat in
        // one folder named after the playlist instead. Requires an amdl build
        // that knows the flag.
        if let folder = sanitizedBatchFolder(batchFolder) {
            arguments += ["--save-subfolder", folder]
        }
        return arguments + urls
    }

    /// Make a playlist name safe to use as a single folder name, including on
    /// FAT32 volumes: path separators and other illegal characters become
    /// underscores, and trailing dots/spaces are dropped.
    static func sanitizedBatchFolder(_ name: String?) -> String? {
        guard var folder = name?.trimmingCharacters(in: .whitespacesAndNewlines), !folder.isEmpty else { return nil }
        let forbidden = CharacterSet(charactersIn: "/\\<>:\"|?*").union(.controlCharacters)
        folder = folder.components(separatedBy: forbidden).joined(separator: "_")
        folder = folder.trimmingCharacters(in: .whitespacesAndNewlines)
        while folder.hasSuffix(".") { folder = String(folder.dropLast()) }
        return folder.isEmpty ? nil : folder
    }

    static func isWrapperProcessRunning() -> Bool {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-f", "wrapper-lite-qemu|wrapper-lite-macos/qemu/bin/qemu-system"]
        pgrep.standardOutput = FileHandle.nullDevice
        pgrep.standardError = FileHandle.nullDevice
        try? pgrep.run()
        pgrep.waitUntilExit()
        return pgrep.terminationStatus == 0
    }

    private func waitForWrapper(orStartAt launcherPath: String?,
                                wrapperURL: URL,
                                attempts: Int = 45,
                                then action: @escaping () -> Void,
                                failure: @escaping (Error) -> Void) {
        checkWrapper(wrapperURL: wrapperURL) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.emit("wrapper-lite 已就绪")
                action()
            case .failure:
                if self.wrapperProcess?.isRunning != true && !Self.isWrapperProcessRunning() {
                    guard let launcherPath, FileManager.default.isExecutableFile(atPath: launcherPath) else {
                        failure(RunnerError.wrapperNotReady("未找到 wrapper-lite 启动脚本。请确认 work/wrapper-lite-macos 已存在。"))
                        return
                    }
                    do {
                        try self.startWrapper(at: launcherPath)
                        self.emit("正在启动 wrapper-lite…")
                    } catch {
                        failure(RunnerError.wrapperLaunchFailed(error.localizedDescription))
                        return
                    }
                }
                self.waitUntilWrapperReady(wrapperURL: wrapperURL,
                                           attempts: attempts,
                                           then: action,
                                           failure: failure)
            }
        }
    }

    private func startWrapper(at launcherPath: String) throws {
        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/zsh")
        launcher.arguments = [launcherPath]
        var env = ProcessInfo.processInfo.environment
        let existingPath = env["PATH"] ?? ""
        env["PATH"] = (["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin", existingPath])
            .filter { !$0.isEmpty }.joined(separator: ":")
        launcher.environment = env

        // One combined pipe is continuously consumed. Leaving either child
        // stream unread can fill its buffer and make wrapper-lite hang while
        // the app is waiting for /status.
        let pipe = Pipe()
        launcher.standardOutput = pipe
        launcher.standardError = pipe
        attachOutput(pipe, prefix: "wrapper-lite")

        launcher.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                guard let self, self.wrapperProcess === process else { return }
                self.wrapperProcess = nil
                if process.terminationStatus != 0 {
                    self.emit("wrapper-lite 已退出（代码 \(process.terminationStatus)）")
                }
            }
        }

        try launcher.run()
        wrapperProcess = launcher
    }

    private func waitUntilWrapperReady(wrapperURL: URL,
                                       attempts: Int,
                                       then action: @escaping () -> Void,
                                       failure: @escaping (Error) -> Void) {
        let session = generation
        checkWrapper(wrapperURL: wrapperURL) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.emit("wrapper-lite 已就绪")
                action()
            case .failure(let error):
                guard attempts > 1 else {
                    let detail = error.localizedDescription
                    failure(RunnerError.wrapperNotReady(
                        "wrapper-lite 未就绪（\(detail)）。首次使用请在 Terminal 运行 work/wrapper-lite-macos/login-local.sh 完成一次登录。"))
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    guard self.generation == session else { return }
                    self.waitUntilWrapperReady(wrapperURL: wrapperURL,
                                               attempts: attempts - 1,
                                               then: action,
                                               failure: failure)
                }
            }
        }
    }

    private func checkWrapper(wrapperURL: URL,
                              completion: @escaping (Result<Void, Error>) -> Void) {
        let session = generation
        if let statusProbe {
            statusProbe(wrapperURL) { [weak self] result in
                DispatchQueue.main.async {
                    guard self?.generation == session else { return }
                    completion(result)
                }
            }
            return
        }
        var request = URLRequest(url: wrapperURL.appendingPathComponent("status"))
        request.timeoutInterval = 1.5
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            let deliver: (Result<Void, Error>) -> Void = { result in
                DispatchQueue.main.async {
                    guard self?.generation == session else { return }
                    completion(result)
                }
            }
            if let error {
                deliver(.failure(RunnerError.wrapperUnavailable(error.localizedDescription)))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                deliver(.failure(RunnerError.wrapperUnavailable("没有收到有效响应")))
                return
            }
            guard http.statusCode == 200 else {
                deliver(.failure(RunnerError.wrapperUnavailable("HTTP \(http.statusCode)")))
                return
            }
            guard let data, !data.isEmpty else {
                deliver(.failure(RunnerError.wrapperUnavailable("响应为空")))
                return
            }
            do {
                let envelope = try JSONDecoder().decode(WrapperStatusEnvelope.self, from: data)
                guard envelope.code == 0 else {
                    let message = envelope.msg?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "服务返回错误"
                    deliver(.failure(RunnerError.wrapperUnavailable("code=\(envelope.code) \(message)")))
                    return
                }
                deliver(.success(()))
            } catch {
                deliver(.failure(RunnerError.wrapperUnavailable("响应不是有效的 JSON：\(error.localizedDescription)")))
            }
        }.resume()
    }

    /// Read every chunk from a child process and forward complete lines to the
    /// main queue. This is intentionally shared by amdl and wrapper-lite.
    private func attachOutput(_ pipe: Pipe, prefix: String?) {
        let session = generation
        var buffer = OutputLineBuffer()
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.ioQueue.async {
                for line in buffer.append(data, endOfFile: data.isEmpty) {
                    self?.emit(prefix.map { "[\($0)] \(line)" } ?? line, session: session)
                }
            }
        }
    }

    private func emit(_ line: String, session: UUID? = nil) {
        DispatchQueue.main.async { [weak self] in
            guard let self, session == nil || session == self.generation else { return }
            self.onOutput?(line)
        }
    }

    private func complete(_ completion: @escaping (Result<Void, Error>) -> Void,
                          with result: Result<Void, Error>) {
        DispatchQueue.main.async { completion(result) }
    }

    /// Stop only amdl. Keeping wrapper-lite alive makes subsequent retries
    /// fast and avoids starting a second emulator process for every playlist.
    private func stopDownloader() {
        process?.terminate()
        process = nil
    }

    /// Terminate only the current amdl process while still delivering
    /// onFinished, unlike stopDownloader(), which suppresses the callback
    /// for an intentional stop. The per-song watchdog uses this when one
    /// song stalls, so the queue can mark it timed out and move on.
    func terminateCurrentDownload() {
        process?.terminate()
    }

    /// Stop both children, used when the user explicitly presses Stop.
    func stop() {
        generation = UUID()
        stopDownloader()
        wrapperProcess?.terminate()
        wrapperProcess = nil
    }
}

private struct WrapperStatusEnvelope: Decodable {
    let code: Int
    let msg: String?
}

enum RunnerError: LocalizedError {
    case invalidBinary(String)
    case missingConfig(String)
    case launchFailed(String)
    case wrapperUnavailable(String)
    case wrapperLaunchFailed(String)
    case wrapperNotReady(String)

    var errorDescription: String? {
        switch self {
        case .invalidBinary(let path): return "找不到可执行的 amdl：\(path)"
        case .missingConfig(let path): return "下载器目录缺少 config.yaml：\(path)"
        case .launchFailed(let message): return "启动下载器失败：\(message)"
        case .wrapperUnavailable(let message): return "wrapper-lite 不可用：\(message)"
        case .wrapperLaunchFailed(let message): return "启动 wrapper-lite 失败：\(message)"
        case .wrapperNotReady(let message): return message
        }
    }
}
