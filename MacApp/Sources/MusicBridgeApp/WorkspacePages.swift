import AppKit
import SwiftUI

// MARK: - Local Library Scanner (Read-Only, Async)

struct LocalAudioTrack: Identifiable, Hashable {
    let id: String
    let url: URL
    let title: String
    let folder: String
    let format: String
    let sizeBytes: Int64
    let modifiedAt: Date
}

@MainActor
final class LocalLibraryStore: ObservableObject {
    @Published private(set) var tracks: [LocalAudioTrack] = []
    @Published private(set) var loading = false
    @Published private(set) var totalBytes: Int64 = 0
    @Published private(set) var folderNames: [String] = []

    private var scanTask: Task<Void, Never>?

    func refresh(root: URL) {
        scanTask?.cancel()
        loading = true
        scanTask = Task.detached(priority: .utility) {
            let result = Self.scanSync(root: root)
            if Task.isCancelled { return }
            await MainActor.run {
                self.tracks = result.tracks
                self.totalBytes = result.totalBytes
                self.folderNames = result.folders
                self.loading = false
            }
        }
    }

    nonisolated private static func scanSync(root: URL) -> (tracks: [LocalAudioTrack], totalBytes: Int64, folders: [String]) {
        let audioExts: Set<String> = ["m4a", "flac", "mp3", "alac", "aac", "wav", "aiff", "aif"]
        let roots = [
            ("下载曲库", root.appendingPathComponent("AM-DL downloads", isDirectory: true)),
            ("NCM 解码", root.appendingPathComponent("NCM 导入", isDirectory: true))
        ]
        var found: [LocalAudioTrack] = []
        var total: Int64 = 0
        var folders: Set<String> = []
        let fm = FileManager.default
        for (groupLabel, dir) in roots {
            guard fm.fileExists(atPath: dir.path) else { continue }
            guard let enumerator = fm.enumerator(
                at: dir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let url as URL in enumerator {
                let ext = url.pathExtension.lowercased()
                guard audioExts.contains(ext) else { continue }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
                guard values?.isRegularFile == true else { continue }
                let size = Int64(values?.fileSize ?? 0)
                guard size >= 32 * 1024 else { continue }
                let modified = values?.contentModificationDate ?? .distantPast
                let parent = url.deletingLastPathComponent().lastPathComponent
                let folderName = (parent == dir.lastPathComponent) ? groupLabel : parent
                let formatLabel: String = {
                    switch ext {
                    case "m4a": return "ALAC / M4A"
                    case "flac": return "FLAC"
                    case "mp3": return "MP3"
                    case "wav": return "WAV"
                    case "aiff", "aif": return "AIFF"
                    default: return ext.uppercased()
                    }
                }()
                total += size
                folders.insert(folderName)
                found.append(LocalAudioTrack(
                    id: url.path,
                    url: url,
                    title: url.deletingPathExtension().lastPathComponent,
                    folder: folderName,
                    format: formatLabel,
                    sizeBytes: size,
                    modifiedAt: modified
                ))
            }
        }
        found.sort { $0.modifiedAt > $1.modifiedAt }
        let sortedFolders = folders.sorted { $0.localizedCompare($1) == .orderedAscending }
        return (found, total, sortedFolders)
    }
}

// MARK: - Queue Page (AMDL-inspired live track queue)

struct QueuePageView: View {
    enum Filter: String, CaseIterable, Identifiable {
        case all = "全部"
        case active = "进行中"
        case done = "已完成"
        case attention = "跳过与异常"
        var id: String { rawValue }
    }

    @ObservedObject var model: BridgeModel
    let onGoHome: () -> Void
    let onGoImport: () -> Void
    var onOpenSettings: ((SettingsPage.Section) -> Void)? = nil

    @State private var filter: Filter = .all

    private var entries: [DownloadJobEntry] {
        model.currentJob?.entries ?? []
    }

    private var filteredEntries: [(offset: Int, element: DownloadJobEntry)] {
        let indexed = Array(entries.enumerated())
        switch filter {
        case .all:
            return indexed
        case .active:
            return indexed.filter { $0.element.state == .downloading || $0.element.state == .pending }
        case .done:
            return indexed.filter { $0.element.state == .downloaded }
        case .attention:
            return indexed.filter { $0.element.state == .skipped || $0.element.state == .failed || $0.element.state == .timedOut }
        }
    }

    private func count(for filter: Filter) -> Int {
        switch filter {
        case .all: return entries.count
        case .active: return entries.filter { $0.state == .downloading || $0.state == .pending }.count
        case .done: return entries.filter { $0.state == .downloaded }.count
        case .attention: return entries.filter { $0.state == .skipped || $0.state == .failed || $0.state == .timedOut }.count
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("下载队列")
                        .font(.system(size: 21, weight: .semibold))
                        .tracking(-0.35)
                        .foregroundStyle(Paint.ink)
                    Text(model.currentJob.map { "当前任务：\($0.name)" } ?? "实时追踪每首曲目的匹配、封装与入库进度。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Paint.secondary)
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    if !model.busy && !model.importing && (model.completed > 0 || !entries.isEmpty) {
                        Button("前往导入 iPod") { onGoImport() }
                            .buttonStyle(MBSecondaryButtonStyle())
                    }
                    if model.busy {
                        Button("停止任务") { model.startOrStop() }
                            .buttonStyle(MBSecondaryButtonStyle(destructive: true))
                    } else if !model.source.isEmpty {
                        Button("继续下载") { model.startOrStop() }
                            .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 14))
                            .disabled(model.importing || model.loadingLocalState)
                    }
                }
            }

            if model.failed && !model.busy {
                queueErrorBanner
            }

            queueOverviewCard

            if !model.reviewableSkips.isEmpty {
                reviewBannerCard
            }

            queueListSection
        }
    }

    private var queueErrorBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Paint.red)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.taskTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                Text(model.taskDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paint.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 10)
            HStack(spacing: 8) {
                if let onOpenSettings {
                    if model.componentsMissing {
                        Button("下载组件") { onOpenSettings(.components) }
                            .buttonStyle(MBPrimaryButtonStyle(height: 26, horizontalPadding: 10))
                    } else if !model.wrapperReady {
                        Button("检查登录") { onOpenSettings(.appleAccount) }
                            .buttonStyle(MBPrimaryButtonStyle(height: 26, horizontalPadding: 10))
                    }
                    Button("查看日志") { onOpenSettings(.logs) }
                        .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 10))
                }
                Button("知道了") { model.dismissFailure() }
                    .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 10))
            }
        }
        .padding(15)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Paint.red.opacity(0.35), lineWidth: 1)
        )
    }

    private var queueOverviewCard: some View {
        let tone: MBStatusPill.Tone = model.failed ? .danger : (model.busy ? .active : (model.completed > 0 ? .success : .neutral))
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                MBStatusPill(text: model.phase, tone: tone)
                Text(model.taskTitle)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Paint.ink)
                    .lineLimit(1)
                    .padding(.leading, 4)
                Spacer()
                Text("\(Int(model.percent))%")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Paint.ink)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.065))
                    Capsule()
                        .fill(model.failed ? Paint.red : Paint.blue)
                        .frame(width: proxy.size.width * min(1, max(0, model.percent / 100)))
                }
            }
            .frame(height: 6)
            .padding(.horizontal, 18)
            .padding(.top, 11)

            HStack(spacing: 12) {
                Text(model.taskDetail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paint.secondary)
                    .lineLimit(1)
                Spacer()
                HStack(spacing: 14) {
                    miniStat("总计", model.queue.map(String.init) ?? "\(entries.count)")
                    miniStat("已入库", "\(model.completed)", color: Paint.green)
                    miniStat("跳过", "\(model.skipped)", color: model.skipped > 0 ? Paint.amber : Paint.secondary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
        }
        .cardSurface()
    }

    private func miniStat(_ label: String, _ value: String, color: Color = Paint.ink) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(Paint.tertiary)
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
        }
    }

    private var reviewBannerCard: some View {
        VStack(spacing: 0) {
            DisclosureHeaderRow(
                title: "可人工复核的跳过曲目",
                detail: "\(model.reviewableSkips.count) 首有近似候选",
                expanded: model.reviewsExpanded
            ) {
                model.reviewsExpanded.toggle()
            }
            if model.reviewsExpanded {
                MBHairline()
                ForEach(Array(model.reviewableSkips.enumerated()), id: \.element.id) { index, skip in
                    if index > 0 { MBHairline() }
                    HStack(alignment: .center, spacing: 14) {
                        VStack(alignment: .leading, spacing: 2.5) {
                            Text(skip.artist.isEmpty ? skip.title : "\(skip.title) · \(skip.artist)")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(Paint.ink)
                            Text("候选：《\(skip.candidateTitle)》· \(skip.candidateArtist)（匹配度 \(Int((skip.score * 100).rounded()))%）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Paint.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("下载此候选") { model.downloadReview(skip) }
                            .buttonStyle(MBSecondaryButtonStyle())
                            .disabled(model.busy || model.importing)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                }
            }
        }
        .cardSurface()
    }

    private var queueListSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                ForEach(Filter.allCases) { item in
                    let active = filter == item
                    Button { filter = item } label: {
                        HStack(spacing: 5) {
                            Text(item.rawValue)
                                .font(.system(size: 12, weight: active ? .semibold : .regular))
                            Text("\(count(for: item))")
                                .font(.system(size: 11, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(active ? Paint.blue : Paint.tertiary)
                        }
                        .foregroundStyle(active ? Paint.ink : Paint.secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(active ? Color.white : Color.clear)
                        )
                        .overlay {
                            if active {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Paint.line, lineWidth: 0.75)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }

            if entries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "tray")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(Paint.tertiary)
                    Text("队列为空")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Paint.ink)
                    Text("粘贴歌单或专辑链接后，每首曲目的匹配与封装进度都会实时显示在这里。")
                        .font(.system(size: 12))
                        .foregroundStyle(Paint.secondary)
                    Button("前往主页添加链接") { onGoHome() }
                        .buttonStyle(MBPrimaryButtonStyle(height: 32, horizontalPadding: 14))
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
                .cardSurface()
            } else if filteredEntries.isEmpty {
                Text("当前筛选条件下没有曲目。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 36)
                    .cardSurface()
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredEntries.enumerated()), id: \.offset) { idx, pair in
                        if idx > 0 { MBHairline() }
                        queueEntryRow(index: pair.offset + 1, entry: pair.element)
                    }
                }
                .cardSurface()
            }
        }
    }

    private func queueEntryRow(index: Int, entry: DownloadJobEntry) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(String(format: "%02d", index))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Paint.tertiary)
                .frame(width: 26, alignment: .trailing)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(entry.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Paint.ink)
                        .lineLimit(1)
                    if entry.source == "netease" {
                        Text("网易云补下")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Paint.blue)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Paint.blue.opacity(0.10), in: Capsule())
                    }
                }
                Text(
                    [entry.artist, entry.album, entry.detail]
                        .compactMap { $0 }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                )
                .font(.system(size: 11.5))
                .foregroundStyle(Paint.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: 10)

            entryStatePill(entry.state)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func entryStatePill(_ state: DownloadJobEntryState) -> some View {
        switch state {
        case .pending:
            return MBStatusPill(text: "排队中", tone: .neutral)
        case .downloading:
            return MBStatusPill(text: "下载中", tone: .active)
        case .downloaded:
            return MBStatusPill(text: "已入库", tone: .success)
        case .skipped:
            return MBStatusPill(text: "已跳过", tone: .warning)
        case .failed:
            return MBStatusPill(text: "失败", tone: .danger)
        case .timedOut:
            return MBStatusPill(text: "超时跳过", tone: .danger)
        }
    }
}

// MARK: - Local Library Page (AMDL-inspired media library browser)

struct LocalLibraryPageView: View {
    @ObservedObject var model: BridgeModel
    @ObservedObject var store: LocalLibraryStore
    let onGoImport: () -> Void
    let onGoHome: () -> Void

    @State private var searchText = ""
    @State private var selectedFolder: String? = nil

    private var filteredTracks: [LocalAudioTrack] {
        store.tracks.filter { track in
            if let folder = selectedFolder, track.folder != folder { return false }
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return true }
            let query = searchText.lowercased()
            return track.title.lowercased().contains(query) || track.folder.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("资料库")
                        .font(.system(size: 21, weight: .semibold))
                        .tracking(-0.35)
                        .foregroundStyle(Paint.ink)
                    Text(
                        store.tracks.isEmpty
                            ? "本地下载与解码后的无损音乐会自动归档于此。"
                            : "已收录 \(store.tracks.count) 首曲目 · \(store.folderNames.count) 个专辑/目录 · 共 \(ByteCountFormatter.string(fromByteCount: store.totalBytes, countStyle: .file))"
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.secondary)
                }
                Spacer(minLength: 12)
                HStack(spacing: 8) {
                    Button {
                        store.refresh(root: model.root)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.clockwise").font(.system(size: 11.5))
                            Text(store.loading ? "扫描中…" : "刷新")
                        }
                    }
                    .buttonStyle(MBSecondaryButtonStyle())
                    .disabled(store.loading)

                    Button("在访达中打开") { NSWorkspace.shared.open(model.root) }
                        .buttonStyle(MBSecondaryButtonStyle())

                    if !store.tracks.isEmpty {
                        Button("导入到 iPod") { onGoImport() }
                            .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 13))
                    }
                }
            }

            if store.tracks.isEmpty && !store.loading {
                VStack(spacing: 12) {
                    Image(systemName: "music.quarternote.3")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Paint.tertiary)
                    Text("本地资料库还没有曲目")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Paint.ink)
                    Text("从主页粘贴歌单链接下载，或在解码页还原 .ncm 文件后，曲目会立即出现在这里。")
                        .font(.system(size: 12))
                        .foregroundStyle(Paint.secondary)
                    Button("前往主页开始下载") { onGoHome() }
                        .buttonStyle(MBPrimaryButtonStyle(height: 32, horizontalPadding: 14))
                        .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 52)
                .cardSurface()
            } else {
                toolbarRow
                trackListCard
            }
        }
    }

    private var toolbarRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.placeholder)
                TextField("搜索曲目或专辑目录…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                if !searchText.isEmpty {
                    Button { searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Paint.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11)
            .frame(height: 32)
            .frame(maxWidth: 280)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Paint.line, lineWidth: 0.75))

            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    folderChip("全部目录", count: store.tracks.count, active: selectedFolder == nil) {
                        selectedFolder = nil
                    }
                    ForEach(store.folderNames, id: \.self) { folder in
                        let c = store.tracks.filter { $0.folder == folder }.count
                        folderChip(folder, count: c, active: selectedFolder == folder) {
                            selectedFolder = folder
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func folderChip(_ title: String, count: Int, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(title)
                    .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.system(size: 10.5))
                    .monospacedDigit()
                    .foregroundStyle(active ? Paint.blue : Paint.tertiary)
            }
            .foregroundStyle(active ? Paint.ink : Paint.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .background(
                Capsule().fill(active ? Color.white : SurfacePalette.subtleFill)
            )
            .overlay {
                if active {
                    Capsule().strokeBorder(Paint.line, lineWidth: 0.75)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var trackListCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("曲目")
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("目录")
                    .frame(width: 150, alignment: .leading)
                Text("格式")
                    .frame(width: 82, alignment: .leading)
                Text("大小")
                    .frame(width: 68, alignment: .trailing)
                Text("")
                    .frame(width: 30)
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Paint.tertiary)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(SurfacePalette.subSidebar.opacity(0.7))

            MBHairline(inset: 0)

            if filteredTracks.isEmpty {
                Text("没有匹配「\(searchText)」的曲目。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 34)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(filteredTracks.prefix(200).enumerated()), id: \.element.id) { idx, track in
                        if idx > 0 { MBHairline() }
                        HStack(spacing: 12) {
                            HStack(spacing: 10) {
                                Image(systemName: "music.note")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Paint.tertiary)
                                    .frame(width: 16)
                                Text(track.title)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Paint.ink)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text(track.folder)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Paint.secondary)
                                .lineLimit(1)
                                .frame(width: 150, alignment: .leading)

                            Text(track.format)
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Paint.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(SurfacePalette.subtleFill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                .frame(width: 82, alignment: .leading)

                            Text(ByteCountFormatter.string(fromByteCount: track.sizeBytes, countStyle: .file))
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(Paint.secondary)
                                .frame(width: 68, alignment: .trailing)

                            Button {
                                NSWorkspace.shared.activateFileViewerSelecting([track.url])
                            } label: {
                                Image(systemName: "folder")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Paint.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("在访达中定位")
                            .frame(width: 30, alignment: .center)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .cardSurface()
    }
}
