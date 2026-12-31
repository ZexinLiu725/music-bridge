import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct BridgeView: View {
    @ObservedObject var model: BridgeModel
    @StateObject private var libraryStore = LocalLibraryStore()
    @FocusState private var inputFocused: Bool
    @State private var page: Page = .home
    @State private var settingsSection: SettingsPage.Section = .appleAccount
    @State private var ncmDropTargeted = false
    @State private var folderDropTargeted = false
    @State private var importSourceMode: ImportSourceMode = .playlist
    @State private var previewIPodModel: IPodVisualModel = .classic
    @Namespace private var navNamespace

    private enum ImportSourceMode: String, CaseIterable, Identifiable {
        case playlist = "下载歌单"
        case folder = "本地文件夹"
        var id: String { rawValue }
    }

    private enum Page: CaseIterable {
        case home, queue, library, importMusic, decode, settings

        var title: String {
            switch self {
            case .home: return "主页"
            case .queue: return "队列"
            case .library: return "资料库"
            case .importMusic: return "导入 iPod"
            case .decode: return "NCM 解码"
            case .settings: return "设置"
            }
        }

        var icon: String {
            switch self {
            case .home: return "house"
            case .queue: return "list.bullet"
            case .library: return "books.vertical"
            case .importMusic: return "tray.and.arrow.down"
            case .decode: return "lock.open"
            case .settings: return "gearshape"
            }
        }

        var activeIcon: String {
            switch self {
            case .home: return "house.fill"
            case .queue: return "list.bullet"
            case .library: return "books.vertical.fill"
            case .importMusic: return "tray.and.arrow.down.fill"
            case .decode: return "lock.open.fill"
            case .settings: return "gearshape.fill"
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func switchPage(_ target: Page) {
        if reduceMotion {
            page = target
        } else {
            withAnimation(MBMotion.snappy) { page = target }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            sidebar
            Rectangle().fill(Paint.line).frame(width: 0.75)
            mainContent
        }
        .background(WindowBackdrop())
        .animation(reduceMotion ? nil : MBMotion.smooth, value: model.reviewsExpanded)
        .animation(reduceMotion ? nil : MBMotion.snappy, value: importSourceMode)
        .animation(reduceMotion ? nil : MBMotion.snappy, value: model.folderPresentation)
        .onAppear {
            libraryStore.refresh(root: model.root)
            if let autoURL = ProcessInfo.processInfo.environment["MB_AUTOSTART_URL"], !autoURL.isEmpty, !model.busy {
                model.source = autoURL
                page = .queue
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(800))
                    if !model.busy { model.startOrStop() }
                }
            }
            if let initial = ProcessInfo.processInfo.environment["MB_INITIAL_PAGE"] {
                switch initial {
                case "queue": page = .queue
                case "library": page = .library
                case "import": page = .importMusic
                case "decode": page = .decode
                case "settings": page = .settings
                default: page = .home
                }
            }
        }
        .onChange(of: model.completed) { _, _ in libraryStore.refresh(root: model.root) }
        .onChange(of: model.busy) { _, busy in if !busy { libraryStore.refresh(root: model.root) } }
        .onChange(of: model.device?.identity.profileID) { _, id in
            if let id { previewIPodModel = IPodVisualModel.matching(profileID: id) }
        }
        .onChange(of: model.logsExpanded) { _, expanded in
            if expanded {
                settingsSection = .logs
                switchPage(.settings)
            }
        }
        .onChange(of: model.settingsExpanded) { _, expanded in
            if expanded { switchPage(.settings) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mbGoDownload)) { _ in switchPage(.home) }
        .onReceive(NotificationCenter.default.publisher(for: .mbGoImport)) { _ in switchPage(.importMusic) }
        .onReceive(NotificationCenter.default.publisher(for: .mbGoDecode)) { _ in switchPage(.decode) }
        .onReceive(NotificationCenter.default.publisher(for: .mbGoSettings)) { _ in switchPage(.settings) }
        .foregroundStyle(Paint.ink)
        .font(.system(size: 13))
        .preferredColorScheme(.light)
        .environment(\.legibilityWeight, .regular)
        .ignoresSafeArea()
        .sheet(item: $model.nativePresentation) { presentation in
            switch presentation {
            case .plan(let plan):
                NativePlanReview(
                    model: model,
                    plan: plan,
                    confirm: { model.confirmNativeImport(plan) },
                    cancel: { model.cancelNativeImport() }
                )
                .interactiveDismissDisabled()
            case .conversion(let review):
                NativeConversionSelection(
                    model: model,
                    review: review,
                    convert: { model.convertNativeSelections(review, selectedIDs: $0) },
                    skip: { model.skipNativeConversions(review) }
                )
                .interactiveDismissDisabled()
            case .initialize(let request):
                NativeInitializationView(model: model, request: request)
                    .interactiveDismissDisabled()
            }
        }
        .sheet(item: $model.rockboxPreview) { preview in
            RockboxPlanReview(
                preview: preview,
                confirm: { model.confirmRockboxImport(preview) },
                cancel: { model.cancelRockboxPreview() }
            )
            .interactiveDismissDisabled()
        }
    }

    // MARK: - Main Content Container

    @ViewBuilder
    private var mainContent: some View {
        if page == .settings {
            VStack(spacing: 0) {
                if let update = model.availableUpdate {
                    updateBanner(update)
                        .padding(.horizontal, 24)
                        .padding(.top, 18)
                }
                SettingsPage(model: model, selectedSection: $settingsSection)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        } else {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 18) {
                    if let update = model.availableUpdate {
                        updateBanner(update)
                    }
                    Group {
                        switch page {
                        case .home:
                            homePage
                        case .queue:
                            QueuePageView(
                                model: model,
                                onGoHome: { switchPage(.home) },
                                onGoImport: { switchPage(.importMusic) },
                                onOpenSettings: { section in
                                    settingsSection = section
                                    if section == .logs { model.logsExpanded = true }
                                    switchPage(.settings)
                                }
                            )
                        case .library:
                            LocalLibraryPageView(
                                model: model,
                                store: libraryStore,
                                onGoImport: { switchPage(.importMusic) },
                                onGoHome: { switchPage(.home) }
                            )
                        case .importMusic:
                            importPage
                        case .decode:
                            decodePage
                        case .settings:
                            EmptyView()
                        }
                    }
                    .id(page)
                    .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 6)))
                }
                .padding(.horizontal, 34)
                .padding(.top, 32)
                .padding(.bottom, 36)
                .frame(maxWidth: 920, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: - Primary Sidebar (Fluid matchedGeometryEffect pill + IPC3 brand)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                AppBrandBadge(size: 22)
                Text("Music Bridge")
                    .font(.system(size: 13.5, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(Paint.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.bottom, 14)

            navRow(.home)
            navRow(.queue)
            navRow(.library)

            Rectangle()
                .fill(Paint.line)
                .frame(height: 0.75)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)

            navRow(.importMusic)
            navRow(.decode)
            navRow(.settings)

            Spacer(minLength: 16)

            sidebarServiceCapsule
        }
        .padding(.horizontal, 12)
        .padding(.top, 40)
        .padding(.bottom, 14)
        .frame(width: 192)
        .frame(maxHeight: .infinity)
        .background(SurfacePalette.sidebar)
    }

    private func navRow(_ target: Page) -> some View {
        let active = page == target
        return Button { switchPage(target) } label: {
            HStack(spacing: 10) {
                Image(systemName: active ? target.activeIcon : target.icon)
                    .font(.system(size: 13.5, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? Paint.ink : Paint.secondary)
                    .frame(width: 18, alignment: .center)
                Text(target.title)
                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                    .foregroundStyle(active ? Paint.ink : Paint.secondary)
                Spacer(minLength: 4)
                navBadge(for: target)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(SurfacePalette.activeSidebarFill)
                        .matchedGeometryEffect(id: "navPill", in: navNamespace)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func navBadge(for target: Page) -> some View {
        switch target {
        case .queue:
            if model.busy {
                Text("\(Int(model.percent))%")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Paint.blue)
            } else if let count = model.currentJob?.entries.count, count > 0 {
                Text("\(count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Paint.tertiary)
            }
        case .library:
            if !libraryStore.tracks.isEmpty {
                Text("\(libraryStore.tracks.count)")
                    .font(.system(size: 10.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Paint.tertiary)
            }
        case .importMusic:
            if deviceConnected {
                Circle().fill(Paint.green).frame(width: 6, height: 6)
            }
        default:
            EmptyView()
        }
    }

    private var sidebarServiceCapsule: some View {
        let ready = model.wrapperReady
        let starting = model.wrapperStarting
        let seenReady = model.appleServiceSeenReady
        let missing = model.componentsMissing
        let tint: Color = model.busy || model.importing || model.provisioning || starting
            ? Paint.blue
            : (missing ? Paint.red : (ready ? Paint.green : (seenReady ? Paint.blue : Paint.amber)))
        let primaryLabel: String = {
            if model.provisioning { return "下载组件 · \(Int(model.provisionProgress * 100))%" }
            if model.busy { return "下载中 · \(Int(model.percent))%" }
            if model.importing { return "写入 iPod 中" }
            if missing { return "缺少运行组件" }
            if ready { return "本机服务" }
            if starting { return "正在唤醒服务…" }
            return seenReady ? "本机服务" : "待登录 Apple"
        }()
        let secondaryLabel: String = {
            if model.provisioning { return "支持断点续传" }
            if model.busy { return model.phase }
            if model.importing { return "请勿断开设备" }
            if missing { return "点击一键补齐" }
            if starting { return "后台预热中" }
            if let nick = model.neteaseNickname { return ready ? "在线 · \(nick)" : "网易云已连" }
            if ready { return model.accountStorefront.map { "在线 · \($0.uppercased()) 区" } ?? "在线" }
            return seenReady ? "按需自动启动" : "点击配置"
        }()

        return Button {
            settingsSection = missing ? .components : (ready ? .components : .appleAccount)
            switchPage(.settings)
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tint.opacity(0.14))
                        .frame(width: 28, height: 28)
                    Image(systemName: missing ? "arrow.down.circle" : ((ready || starting || seenReady) ? "desktopcomputer" : "person.crop.circle"))
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(primaryLabel)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Paint.ink)
                        .lineLimit(1)
                    Text(secondaryLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(Paint.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.black.opacity(0.045))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Shared Header & Update Banner

    private func pageHeader<Accessory: View>(
        _ title: String,
        _ subtitle: String? = nil,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 21, weight: .semibold))
                    .tracking(-0.35)
                    .foregroundStyle(Paint.ink)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(Paint.secondary)
                }
            }
            Spacer(minLength: 12)
            accessory()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func updateBanner(_ update: AppRelease) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.down.app")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Paint.blue)
            Text("新版本 \(update.displayVersion) · \(update.title)")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Paint.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            Button("忽略") { model.dismissUpdate() }
                .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 10))
            Button("下载") { NSWorkspace.shared.open(update.pageURL) }
                .buttonStyle(MBPrimaryButtonStyle(height: 26, horizontalPadding: 12))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .cardSurface()
    }

    // MARK: - Page 1: 主页 (Minimal, Visual, Zero Clutter)

    private var identifiedPlatform: PlaylistSource? {
        model.source.isEmpty ? nil : PlaylistSource.identify(model.source)
    }

    private var homePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageHeader("主页") {
                Button {
                    settingsSection = .quality
                    switchPage(.settings)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform")
                            .font(.system(size: 11))
                            .foregroundStyle(Paint.secondary)
                        Text(model.quality.summary)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Paint.ink)
                        Text("·")
                            .foregroundStyle(Paint.tertiary)
                        Text(model.downloadStrategy == .appleFirst ? "Apple 优先" : "网易云优先")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Paint.secondary)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.white, in: Capsule())
                    .overlay(Capsule().strokeBorder(Paint.line, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }

            // Prominent first-run onboarding banner when components are missing or Apple not signed in
            if model.componentsMissing || model.provisioning {
                componentOnboardingCard
            } else if !model.wrapperReady && !model.appleServiceSeenReady {
                appleLoginQuickCard
            }

            heroDownloadCard
            if model.failed && !model.busy && !model.importing {
                errorAlertStrip
            }
            bentoStatusGrid

            if model.busy || model.completed > 0 || model.skipped > 0 {
                liveActivityStrip
            }

            if let playlist = model.selectedPlaylist {
                recentPlaylistCard(playlist)
            } else {
                ipodHeroShowcaseCard
            }
        }
    }

    private var componentOnboardingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Paint.blue.opacity(0.11))
                        .frame(width: 34, height: 34)
                    Image(systemName: "shippingbox.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Paint.blue)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.provisioning ? "正在备齐本地运行组件" : "首次使用需下载运行组件")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Paint.ink)
                    Text(model.appleLoginNote ?? "全自动配置且支持断点续传，无需手动安装 Homebrew。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Paint.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 10)
                if model.provisioning {
                    Button("暂停") { model.cancelProvisioning() }
                        .buttonStyle(MBSecondaryButtonStyle(height: 30, horizontalPadding: 12))
                } else {
                    Button(model.hasComponentResumeData ? "继续断点续传" : "一键下载组件") {
                        model.provisionComponents()
                    }
                    .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 14))
                }
            }
            if model.provisioning {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.065))
                        Capsule()
                            .fill(Paint.blue)
                            .frame(width: proxy.size.width * min(1, max(0.02, model.provisionProgress)))
                            .animation(reduceMotion ? nil : .linear(duration: 0.2), value: model.provisionProgress)
                    }
                }
                .frame(height: 5)
            }
        }
        .padding(16)
        .cardSurface(editing: model.provisioning)
    }

    private var appleLoginQuickCard: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Paint.amber.opacity(0.12))
                    .frame(width: 34, height: 34)
                Image(systemName: "person.crop.circle.badge.exclamationmark")
                    .font(.system(size: 15))
                    .foregroundStyle(Paint.amber)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("登录 Apple 账号")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                Text(model.appleLoginNote ?? "仅在独立窗口验证一次，本应用不保存密码。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paint.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 10)
            Button("立即登录") { model.openAppleLogin() }
                .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 14))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .cardSurface()
    }

    private var heroDownloadCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(inputFocused ? Paint.blue : Paint.placeholder)
                    ZStack(alignment: .leading) {
                        if model.source.isEmpty {
                            Text("粘贴歌单或专辑链接…")
                                .foregroundStyle(Paint.placeholder)
                                .allowsHitTesting(false)
                        }
                        TextField("", text: $model.source)
                            .textFieldStyle(.plain)
                            .focused($inputFocused)
                            .onSubmit {
                                model.startOrStop()
                                if model.busy { switchPage(.queue) }
                            }
                            .onExitCommand { inputFocused = false }
                            .accessibilityLabel("公开歌单链接")
                            .disabled(model.busy || model.importing)
                    }
                    .font(.system(size: 14))

                    if model.source.isEmpty && !model.busy && !model.importing {
                        Button("粘贴") {
                            if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                               !clip.isEmpty {
                                model.source = clip
                            }
                        }
                        .buttonStyle(MBSecondaryButtonStyle(height: 24, horizontalPadding: 9))
                    } else if !model.source.isEmpty && !model.busy && !model.importing {
                        Button {
                            model.source = ""
                            inputFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(Paint.tertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除链接")
                    }
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(SurfacePalette.subSidebar, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(inputFocused ? Paint.blue.opacity(0.65) : Paint.strongLine, lineWidth: inputFocused ? 1.25 : 0.75)
                )

                Button {
                    model.startOrStop()
                    if model.busy { switchPage(.queue) }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: model.busy ? "stop.fill" : "arrow.down")
                            .font(.system(size: 12, weight: .semibold))
                        Text(model.busy ? "停止" : "开始")
                    }
                    .frame(minWidth: 84)
                }
                .buttonStyle(MBPrimaryButtonStyle(height: 42, horizontalPadding: 16, cornerRadius: 9))
                .disabled(model.importing || model.loadingLocalState)
                .keyboardShortcut(.return, modifiers: .command)
            }

            HStack(spacing: 6) {
                platformChip("网易云", matched: identifiedPlatform == .netease)
                platformChip("QQ 音乐", matched: identifiedPlatform == .qq)
                platformChip("酷狗", matched: identifiedPlatform == .kugou)
                platformChip("Apple Music", matched: identifiedPlatform == .apple)
                Spacer(minLength: 8)
                if !model.source.isEmpty && identifiedPlatform == nil {
                    Text("链接格式无法识别")
                        .font(.system(size: 11))
                        .foregroundStyle(Paint.amber)
                } else {
                    Text("⌘↩")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Paint.tertiary)
                }
            }
        }
        .padding(16)
        .cardSurface(editing: inputFocused)
    }

    private func platformChip(_ name: String, matched: Bool) -> some View {
        Text(name)
            .font(.system(size: 11, weight: matched ? .semibold : .regular))
            .foregroundStyle(matched ? Paint.blue : Paint.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(Capsule().fill(matched ? Paint.blue.opacity(0.11) : SurfacePalette.subtleFill))
            .animation(reduceMotion ? nil : MBMotion.snappy, value: matched)
    }

    private var bentoStatusGrid: some View {
        HStack(spacing: 14) {
            bentoCard(
                icon: model.componentsMissing ? "shippingbox" : (model.wrapperReady ? "checkmark.circle.fill" : ((model.wrapperStarting || model.appleServiceSeenReady) ? "bolt.horizontal.circle" : "person.crop.circle")),
                tint: model.componentsMissing ? Paint.red : (model.wrapperReady ? Paint.green : ((model.wrapperStarting || model.appleServiceSeenReady) ? Paint.blue : Paint.amber)),
                label: "下载服务",
                headline: model.componentsMissing ? "缺少组件" : (model.wrapperReady ? "已就绪" : (model.wrapperStarting ? "正在唤醒" : (model.appleServiceSeenReady ? "待机就绪" : "待登录"))),
                detail: model.neteaseNickname ?? (model.componentsMissing ? "需下载组件包" : (model.wrapperReady ? (model.accountStorefront.map { "\($0.uppercased()) 区账号在线" } ?? "本地服务在线") : (model.wrapperStarting ? "后台预热约 15 秒" : (model.appleServiceSeenReady ? "开始下载时自动唤醒" : "点击配置账号"))))
            ) {
                settingsSection = model.componentsMissing ? .components : .appleAccount
                switchPage(.settings)
            }

            bentoCard(
                icon: "books.vertical",
                tint: Paint.blue,
                label: "资料库",
                headline: libraryStore.tracks.isEmpty ? "0 首" : "\(libraryStore.tracks.count) 首",
                detail: libraryStore.tracks.isEmpty
                    ? "尚无本地曲目"
                    : ByteCountFormatter.string(fromByteCount: libraryStore.totalBytes, countStyle: .file)
            ) {
                switchPage(.library)
            }

            bentoCard(
                icon: "ipod",
                tint: deviceConnected ? Paint.green : Paint.secondary,
                label: "iPod",
                headline: model.device?.name ?? "未连接",
                detail: model.device?.availableBytes.map {
                    "可用 \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))"
                } ?? "插入数据线自动识别"
            ) {
                switchPage(.importMusic)
            }
        }
    }

    private func bentoCard(
        icon: String,
        tint: Color,
        label: String,
        headline: String,
        detail: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: icon)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(tint)
                    Text(label)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Paint.secondary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Paint.tertiary)
                }

                Text(headline)
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(Paint.ink)
                    .lineLimit(1)

                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paint.secondary)
                    .lineLimit(1)
            }
            .padding(15)
            .frame(maxWidth: .infinity, alignment: .leading)
            .cardSurface(interactive: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var errorAlertStrip: some View {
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
                Button("查看日志") {
                    settingsSection = .logs
                    model.logsExpanded = true
                    switchPage(.settings)
                }
                .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 10))
                Button("知道了") {
                    model.dismissFailure()
                }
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

    private var liveActivityStrip: some View {
        let tone: MBStatusPill.Tone = model.failed ? .danger : (model.busy ? .active : .success)
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                MBStatusPill(text: model.phase, tone: tone)
                Text(model.taskTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                    .lineLimit(1)
                Spacer()
                Text("\(Int(model.percent))%")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: model.percent))
                    .foregroundStyle(Paint.ink)
                Button("队列") { switchPage(.queue) }
                    .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 10))
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.black.opacity(0.065))
                    Capsule()
                        .fill(model.failed ? Paint.red : Paint.blue)
                        .frame(width: proxy.size.width * min(1, max(0, model.percent / 100)))
                        .animation(reduceMotion ? nil : .linear(duration: 0.16), value: model.percent)
                }
            }
            .frame(height: 5)
            Text(model.taskDetail)
                .font(.system(size: 11.5))
                .foregroundStyle(Paint.secondary)
                .lineLimit(1)
        }
        .padding(16)
        .cardSurface()
    }

    private func recentPlaylistCard(_ playlist: PlaylistSelection) -> some View {
        HStack(spacing: 16) {
            AsyncImage(url: playlist.coverURL) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().aspectRatio(contentMode: .fill)
                default:
                    ZStack {
                        SurfacePalette.subSidebar
                        Image(systemName: "music.note")
                            .font(.system(size: 20))
                            .foregroundStyle(Paint.tertiary)
                    }
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Paint.line, lineWidth: 0.75))

            VStack(alignment: .leading, spacing: 3) {
                Text(playlist.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                    .lineLimit(1)
                Text("\(playlist.tracks.count) 首曲目")
                    .font(.system(size: 12))
                    .foregroundStyle(Paint.secondary)
            }

            Spacer(minLength: 10)

            HStack(spacing: 8) {
                Button("队列") { switchPage(.queue) }
                    .buttonStyle(MBSecondaryButtonStyle())
                Button("导入 iPod") { switchPage(.importMusic) }
                    .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 14))
            }
        }
        .padding(16)
        .cardSurface()
    }

    /// Minimalist visual hero showcasing the photorealistic iPod Classic 3G render.
    private var ipodHeroShowcaseCard: some View {
        HStack(spacing: 28) {
            IPodRenderView(model: .classic, height: 148)
                .padding(.leading, 14)

            VStack(alignment: .leading, spacing: 8) {
                Text("无损入库，一步上机")
                    .font(.system(size: 18, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(Paint.ink)
                Text("ALAC 无损匹配 · Cover Flow 专辑聚合 · 原生与 Rockbox 双模式")
                    .font(.system(size: 12))
                    .foregroundStyle(Paint.secondary)
                HStack(spacing: 10) {
                    Button("导入本地文件夹") {
                        importSourceMode = .folder
                        switchPage(.importMusic)
                    }
                    .buttonStyle(MBPrimaryButtonStyle(height: 32, horizontalPadding: 14))
                    Button("NCM 解码") { switchPage(.decode) }
                        .buttonStyle(MBSecondaryButtonStyle(height: 32, horizontalPadding: 14))
                }
                .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
        .cardSurface()
    }

    // MARK: - Page 4: 导入 iPod (Photorealistic iPod Series + Cover Flow Folder Import)

    private var deviceConnected: Bool { model.device != nil && !model.deviceIOFailure }

    private var displayedIPodModel: IPodVisualModel {
        if let profileID = model.device?.identity.profileID {
            return IPodVisualModel.matching(profileID: profileID)
        }
        return previewIPodModel
    }

    private var importTargetLabel: String {
        if model.device == nil { return "未连接" }
        if model.needsNativeInitialization { return "待初始化" }
        if model.resolvedImportMode == .native { return "原生曲库" }
        if model.resolvedImportMode == .rockbox { return "Rockbox" }
        return "不可用"
    }

    private var importPage: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageHeader("导入 iPod") {
                Button {
                    model.recheckDeviceFiles()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.clockwise").font(.system(size: 11.5, weight: .medium))
                        Text(model.checkingDevice ? "扫描中…" : "重新扫描")
                    }
                }
                .buttonStyle(MBSecondaryButtonStyle())
                .disabled(model.busy || model.importing || model.checkingDevice)
            }

            if model.importing {
                liveActivityStrip
            } else if model.failed {
                errorAlertStrip
            }

            HStack(alignment: .top, spacing: 16) {
                // Left column: Photorealistic iPod visual + Source + Cover Flow presentation + Mode
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .center, spacing: 18) {
                        VStack(spacing: 8) {
                            IPodRenderView(model: displayedIPodModel, height: 118)
                                .id(displayedIPodModel)
                                .transition(.scale(scale: 0.94).combined(with: .opacity))
                                .animation(reduceMotion ? nil : MBMotion.smooth, value: displayedIPodModel)

                            if model.device == nil {
                                HStack(spacing: 4) {
                                    ForEach(IPodVisualModel.allCases) { item in
                                        let active = previewIPodModel == item
                                        Button {
                                            withAnimation(MBMotion.snappy) { previewIPodModel = item }
                                        } label: {
                                            Text(item.rawValue)
                                                .font(.system(size: 10.5, weight: active ? .semibold : .regular))
                                                .lineLimit(1)
                                                .fixedSize(horizontal: true, vertical: false)
                                                .foregroundStyle(active ? Paint.ink : Paint.tertiary)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(
                                                    Capsule().fill(active ? Color.black.opacity(0.075) : Color.clear)
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .frame(minWidth: 150)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(model.device?.name ?? displayedIPodModel.caption)
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Paint.ink)
                                    .lineLimit(1)
                                MBStatusPill(text: model.deviceStatus, tone: deviceConnected ? .success : .neutral)
                            }
                            Text(model.device?.systemDescription ?? "连接数据线自动识别型号与曲库")
                                .font(.system(size: 12))
                                .foregroundStyle(Paint.secondary)

                            if !model.availableDevices.isEmpty {
                                Picker("", selection: Binding(
                                    get: {
                                        model.availableDevices.contains(where: { $0.selectionKey == model.selectedDeviceKey }) ? model.selectedDeviceKey : ""
                                    },
                                    set: { model.selectDevice($0) }
                                )) {
                                    Text("切换设备…").tag("")
                                    ForEach(model.availableDevices, id: \.selectionKey) { candidate in
                                        Text("\(candidate.name) · \(candidate.rootURL.lastPathComponent)").tag(candidate.selectionKey)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 210)
                                .padding(.top, 4)
                                .disabled(model.busy || model.importing)
                            }

                            if let available = model.device?.availableBytes,
                               let total = model.device?.totalBytes, total > 0 {
                                let used = max(0, total - available)
                                let fraction = min(1, max(0, Double(used) / Double(total)))
                                VStack(alignment: .leading, spacing: 5) {
                                    GeometryReader { proxy in
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Color.black.opacity(0.065))
                                            Capsule()
                                                .fill(fraction > 0.92 ? Paint.red : Paint.blue)
                                                .frame(width: proxy.size.width * fraction)
                                        }
                                    }
                                    .frame(height: 5)
                                    Text("可用 \(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                                        .font(.system(size: 11))
                                        .monospacedDigit()
                                        .foregroundStyle(Paint.secondary)
                                }
                                .padding(.top, 6)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(18)

                    MBHairline()

                    // Source Switcher: Downloaded Playlist vs Local Folder
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("导入来源")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Picker("", selection: $importSourceMode) {
                                ForEach(ImportSourceMode.allCases) { item in
                                    Text(item.rawValue).tag(item)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 220)
                            .disabled(model.busy || model.importing)
                        }

                        if importSourceMode == .playlist {
                            HStack(spacing: 10) {
                                Image(systemName: "music.note.list")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Paint.blue)
                                Text(model.selectedPlaylist.map { "\($0.name) · \($0.tracks.count) 首" } ?? "本地下载曲库（增量去重）")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(Paint.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(SurfacePalette.subSidebar, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            VStack(alignment: .leading, spacing: 11) {
                                if let folder = model.selectedFolderURL {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 10) {
                                            Image(systemName: "folder.fill")
                                                .font(.system(size: 14))
                                                .foregroundStyle(Paint.blue)
                                            VStack(alignment: .leading, spacing: 1.5) {
                                                Text(folder.lastPathComponent)
                                                    .font(.system(size: 12.5, weight: .semibold))
                                                    .lineLimit(1)
                                                Text("\(model.selectedFolderTrackCount) 首 · \(ByteCountFormatter.string(fromByteCount: model.selectedFolderBytes, countStyle: .file))")
                                                    .font(.system(size: 11))
                                                    .monospacedDigit()
                                                    .foregroundStyle(Paint.secondary)
                                            }
                                            Spacer(minLength: 6)
                                            Button("更换") { model.chooseImportFolder() }
                                                .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 9))
                                                .disabled(model.busy || model.importing)
                                            Button("清除") { model.clearImportFolder() }
                                                .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 9))
                                                .disabled(model.busy || model.importing)
                                        }
                                        if model.selectedFolderPreflighting {
                                            Text("正在预检音频规格…")
                                                .font(.system(size: 11))
                                                .foregroundStyle(Paint.secondary)
                                        } else if let preflight = model.selectedFolderPreflight {
                                            VStack(alignment: .leading, spacing: 2.5) {
                                                if preflight.sameSpecConvertCount == 0 && preflight.highResDeferredCount == 0 && preflight.unsupportedCount == 0 {
                                                    Text("格式预检通过：全部 \(preflight.directCount) 首可直接原样导入（\(preflight.targetSummary) / MP3 / AAC）。")
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(Paint.green)
                                                } else {
                                                    if preflight.sameSpecConvertCount > 0 {
                                                        Text("· \(preflight.sameSpecConvertCount) 首无损（如 FLAC）将在临时副本中无损封装为 ALAC（不动电脑原文件）")
                                                            .font(.system(size: 11))
                                                            .foregroundStyle(Paint.blue)
                                                    }
                                                    if preflight.highResDeferredCount > 0 {
                                                        Text("· \(preflight.highResDeferredCount) 首高规格无损（>16bit 或 >48kHz），预览后可一键转为 \(preflight.targetSummary)（不动原文件）")
                                                            .font(.system(size: 11))
                                                            .foregroundStyle(Paint.amber)
                                                    }
                                                    if preflight.unsupportedCount > 0 {
                                                        let sample = preflight.unsupportedSamples.joined(separator: "；")
                                                        Text("· \(preflight.unsupportedCount) 首暂不支持原生直拷（\(sample)），建议先转为 ALAC 或改用 Rockbox")
                                                            .font(.system(size: 11))
                                                            .foregroundStyle(Paint.red)
                                                            .fixedSize(horizontal: false, vertical: true)
                                                    }
                                                    if preflight.directCount > 0 {
                                                        Text("· 另有 \(preflight.directCount) 首可直接原样导入")
                                                            .font(.system(size: 11))
                                                            .foregroundStyle(Paint.secondary)
                                                    }
                                                }
                                            }
                                            .padding(.top, 2)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(SurfacePalette.subSidebar, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                } else {
                                    HStack(spacing: 10) {
                                        Image(systemName: folderDropTargeted ? "folder.badge.plus" : "folder")
                                            .font(.system(size: 16))
                                            .foregroundStyle(folderDropTargeted ? Paint.blue : Paint.secondary)
                                        Text(folderDropTargeted ? "松开载入文件夹" : "拖入音乐文件夹，或点击选择")
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(Paint.ink)
                                        Spacer(minLength: 8)
                                        Button("选择文件夹…") { model.chooseImportFolder() }
                                            .buttonStyle(MBSecondaryButtonStyle(height: 28, horizontalPadding: 11))
                                            .disabled(model.busy || model.importing)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 11)
                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(
                                                folderDropTargeted ? Paint.blue : Paint.strongLine,
                                                style: StrokeStyle(lineWidth: folderDropTargeted ? 1.4 : 0.9, dash: [5, 3])
                                            )
                                    )
                                    .onDrop(of: [.fileURL], isTargeted: $folderDropTargeted) { providers in
                                        handleFolderDrop(providers)
                                    }
                                }

                                // Clear, unambiguous 3-way iPod presentation picker (Cover Flow first-class!)
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("呈现方式")
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(Paint.secondary)
                                        Spacer()
                                        Picker("", selection: $model.folderPresentation) {
                                            ForEach(FolderImportPresentation.allCases) { item in
                                                Text(item.rawValue).tag(item)
                                            }
                                        }
                                        .labelsHidden()
                                        .pickerStyle(.segmented)
                                        .frame(width: 300)
                                        .disabled(model.busy || model.importing)
                                    }
                                    Text(folderPresentationSummary)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Paint.secondary)

                                    if model.folderPresentation == .coverFlowAlbum && model.selectedFolderURL != nil {
                                        HStack(alignment: .center, spacing: 14) {
                                            Button {
                                                model.chooseCoverFlowCover()
                                            } label: {
                                                ZStack {
                                                    if let img = model.coverFlowPreviewImage {
                                                        Image(nsImage: img)
                                                            .resizable()
                                                            .interpolation(.high)
                                                            .aspectRatio(contentMode: .fill)
                                                    } else {
                                                        SurfacePalette.subSidebar
                                                        Image(systemName: "opticaldisc")
                                                            .font(.system(size: 22, weight: .light))
                                                            .foregroundStyle(Paint.tertiary)
                                                    }
                                                }
                                                .frame(width: 68, height: 68)
                                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                        .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.75)
                                                )
                                            }
                                            .buttonStyle(.plain)
                                            .help("点击更换 Cover Flow 专辑封面")

                                            VStack(alignment: .leading, spacing: 7) {
                                                TextField("Cover Flow 专辑名", text: $model.coverFlowAlbumName)
                                                    .textFieldStyle(.plain)
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .padding(.horizontal, 9)
                                                    .frame(height: 30)
                                                    .background(Color.white, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                                    .overlay(
                                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                            .strokeBorder(Paint.line, lineWidth: 0.75)
                                                    )
                                                    .disabled(model.busy || model.importing)

                                                HStack(spacing: 8) {
                                                    Button("更换封面…") { model.chooseCoverFlowCover() }
                                                        .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 10))
                                                        .disabled(model.busy || model.importing)
                                                    if model.coverFlowCustomCoverURL != nil {
                                                        Button("恢复默认") { model.resetCoverFlowCover() }
                                                            .buttonStyle(MBSecondaryButtonStyle(height: 26, horizontalPadding: 9))
                                                            .disabled(model.busy || model.importing)
                                                    }
                                                    Spacer(minLength: 0)
                                                    Text(model.coverFlowCustomCoverURL == nil ? "默认封面预览" : "已选自定义封面")
                                                        .font(.system(size: 10.5))
                                                        .foregroundStyle(Paint.tertiary)
                                                }
                                            }
                                        }
                                        .padding(12)
                                        .background(SurfacePalette.subSidebar, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                                        .transition(.opacity.combined(with: .offset(y: -4)))

                                        if !model.ffmpegAvailable {
                                            Text("提示：当前 Mac 未安装 FFmpeg，无法改写单曲副本标签，建议改选「仅建播放列表」或安装 FFmpeg。")
                                                .font(.system(size: 11))
                                                .foregroundStyle(Paint.amber)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(18)

                    MBHairline()

                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("写入模式")
                                .font(.system(size: 13, weight: .medium))
                            Spacer()
                            Picker("", selection: $model.importMode) {
                                ForEach(IPodImportMode.allCases) { mode in
                                    Text(mode.rawValue).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 220)
                            .disabled(model.busy || model.importing)
                        }

                        Button {
                            if importSourceMode == .folder {
                                model.importSelectedFolder()
                            } else {
                                model.importMusic()
                            }
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "tray.and.arrow.down.fill")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text(importSourceMode == .folder
                                     ? (model.selectedFolderURL == nil ? "选择文件夹并预览" : "预览并导入文件夹")
                                     : model.importActionTitle)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(MBPrimaryButtonStyle(height: 38, horizontalPadding: 16, cornerRadius: 9))
                        .disabled(
                            !model.canImport
                                || (model.resolvedImportMode == nil && !model.needsNativeInitialization)
                                || (model.needsNativeInitialization && model.device?.identity.nativeFamilyUnsupported == true)
                                || (model.resolvedImportMode == .native && model.device?.identity.permitsNativeImport != true)
                                || (importSourceMode == .folder && model.selectedFolderURL != nil && model.selectedFolderTrackCount == 0)
                        )
                    }
                    .padding(18)
                }
                .frame(maxWidth: .infinity)
                .cardSurface()

                // Right column: Concise hardware metadata + crisp safety pills
                VStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            MBSectionHeading(icon: "cpu", title: "设备参数")
                            if let device = model.device {
                                Button("详情") { model.compatibilityDetails = true }
                                    .buttonStyle(MBSecondaryButtonStyle(height: 24, horizontalPadding: 9))
                                    .popover(isPresented: $model.compatibilityDetails) {
                                        IPodCompatibilityDetails(model: model, device: device)
                                    }
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 13)

                        MBHairline()
                        MBKeyValueRow(label: "导入目标", value: importTargetLabel, valueColor: Paint.ink)
                        MBHairline()
                        MBKeyValueRow(label: "文件系统", value: model.device?.formatDescription ?? "—")
                        MBHairline()
                        MBKeyValueRow(label: "写入权限", value: model.device.map { $0.writeState.rawValue } ?? "—")
                        MBHairline()
                        MBKeyValueRow(label: "机型配置", value: model.device?.identity.importProfile?.name ?? "—")
                        MBHairline()
                        MBKeyValueRow(label: "挂载路径", value: model.device?.rootURL.path ?? "—", monospaced: true)
                    }
                    .cardSurface()

                    VStack(alignment: .leading, spacing: 8) {
                        MBSectionHeading(icon: "checkmark.shield", title: "写入保护")
                        compactSafetyRow("只增不删", "保留设备全部旧歌")
                        compactSafetyRow("自动去重", "已有曲目跳过复制")
                        compactSafetyRow("冲突保护", "同名异件绝不覆盖")
                        compactSafetyRow("自动备份", "原生写盘前强制备份")
                    }
                    .padding(16)
                    .cardSurface()
                }
                .frame(width: 310)
            }

            if model.importing {
                EmptyView()
            }

            if let task = model.nativeTask {
                NativeTaskSummary(model: model, task: task)
                    .cardSurface()
            }
        }
    }

    private var folderPresentationSummary: String {
        switch model.folderPresentation {
        case .keepOriginal:
            return "保留每首歌原本的专辑与封面，不额外建列表。"
        case .playlistOnly:
            return "保留原专辑与封面，仅在「播放列表」新建同名列表。"
        case .coverFlowAlbum:
            return "不改电脑原文件，仅在设备副本中聚合为单张 Cover Flow 封面专辑。"
        }
    }

    private func compactSafetyRow(_ title: String, _ detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 11))
                .foregroundStyle(Paint.green)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Paint.ink)
            Spacer()
            Text(detail)
                .font(.system(size: 11))
                .foregroundStyle(Paint.secondary)
        }
    }

    // MARK: - Page 5: NCM 解码 (Minimal drag-and-drop)

    private var decodePage: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageHeader("NCM 解码") {
                Button("资料库") { switchPage(.library) }
                    .buttonStyle(MBSecondaryButtonStyle())
            }

            VStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ncmDropTargeted ? Paint.blue.opacity(0.08) : SurfacePalette.subSidebar)
                        .frame(width: 52, height: 52)
                    Image(systemName: ncmDropTargeted ? "arrow.down.doc.fill" : "lock.open.fill")
                        .font(.system(size: 21, weight: .medium))
                        .foregroundStyle(ncmDropTargeted ? Paint.blue : Paint.secondary)
                }

                VStack(spacing: 4) {
                    Text(ncmDropTargeted ? "松开开始解码" : "拖入 .ncm 文件或文件夹")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Paint.ink)
                    Text("离线无损还原原编码、封面与曲目标签")
                        .font(.system(size: 12))
                        .foregroundStyle(Paint.secondary)
                }

                Button {
                    model.importNCM()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus").font(.system(size: 12, weight: .semibold))
                        Text("选择文件…")
                    }
                }
                .buttonStyle(MBPrimaryButtonStyle(height: 36, horizontalPadding: 18, cornerRadius: 9))
                .disabled(model.busy || model.importing)
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 44)
            .padding(.horizontal, 24)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        ncmDropTargeted ? Paint.blue : Paint.strongLine,
                        style: StrokeStyle(lineWidth: ncmDropTargeted ? 1.5 : 1, dash: [6, 4])
                    )
            )
            .animation(reduceMotion ? nil : MBMotion.snappy, value: ncmDropTargeted)
            .onDrop(of: [.fileURL], isTargeted: $ncmDropTargeted) { providers in
                handleNCMDrop(providers)
            }

            if model.busy {
                liveActivityStrip
            } else if model.failed {
                errorAlertStrip
            }

            HStack(spacing: 14) {
                decodeRuleCard(icon: "folder", title: "输出位置", detail: "项目目录 / NCM 导入")
                decodeRuleCard(icon: "tag", title: "自动命名", detail: "按标签规范为「歌手 - 歌名」")
                decodeRuleCard(icon: "ipod", title: "自动衔接", detail: "Rockbox 已连时自动进入导入")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func decodeRuleCard(icon: String, title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(Paint.blue)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Paint.ink)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(Paint.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .cardSurface()
    }

    private func handleFolderDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !model.busy, !model.importing else { return false }
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            DispatchQueue.main.async {
                model.selectImportFolder(url)
            }
        }
        return true
    }

    private func handleNCMDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !model.busy, !model.importing else { return false }
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                if let url {
                    lock.lock(); urls.append(url); lock.unlock()
                }
            }
        }
        group.notify(queue: .main) {
            if !urls.isEmpty { model.importNCM(urls: urls) }
        }
        return !providers.isEmpty
    }
}
