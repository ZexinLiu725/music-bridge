import AppKit
import SwiftUI

/// AMDL-inspired two-column settings workspace:
/// grouped secondary sidebar on the left, crisp white form cards on the right.
struct SettingsPage: View {
    enum Section: String, CaseIterable, Identifiable {
        case appleAccount
        case neteaseAccount
        case quality
        case files
        case components
        case logs
        case maintenance
        case about

        var id: String { rawValue }

        var title: String {
            switch self {
            case .appleAccount: return "Apple 账号"
            case .neteaseAccount: return "网易云账号"
            case .quality: return "音质与通道"
            case .files: return "封面与文件"
            case .components: return "组件与服务"
            case .logs: return "运行日志"
            case .maintenance: return "设备维护"
            case .about: return "关于"
            }
        }

        var icon: String {
            switch self {
            case .appleAccount: return "person.crop.circle"
            case .neteaseAccount: return "music.note.list"
            case .quality: return "waveform"
            case .files: return "photo.on.rectangle"
            case .components: return "shippingbox"
            case .logs: return "clock.arrow.circlepath"
            case .maintenance: return "wrench.and.screwdriver"
            case .about: return "info.circle"
            }
        }
    }

    @ObservedObject var model: BridgeModel
    @Binding var selectedSection: Section
    @State private var copiedLogs = false
    @Namespace private var settingsNavNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            subSidebar
            Rectangle().fill(Paint.line).frame(width: 0.75)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 22) {
                    sectionContent
                }
                .padding(.horizontal, 34)
                .padding(.top, 34)
                .padding(.bottom, 40)
                .frame(maxWidth: 740, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.logsExpanded) { _, expanded in
            if expanded { selectedSection = .logs }
        }
        .onChange(of: model.neteaseQRImage != nil) { _, hasQR in
            if hasQR { selectedSection = .neteaseAccount }
        }
    }

    // MARK: - Secondary Sidebar (AMDL rhythm)

    private var subSidebar: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 18) {
                Text("设置")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 2)

                sidebarGroup("账号", items: [.appleAccount, .neteaseAccount])
                sidebarGroup("下载与曲库", items: [.quality, .files])
                sidebarGroup("服务与维护", items: [.components, .logs, .maintenance])
                sidebarGroup("此应用", items: [.about])
            }
            .padding(.horizontal, 12)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .frame(width: 188)
        .frame(maxHeight: .infinity)
        .background(SurfacePalette.subSidebar)
    }

    private func sidebarGroup(_ header: String, items: [Section]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(header)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Paint.tertiary)
                .padding(.horizontal, 10)
                .padding(.bottom, 4)

            ForEach(items) { item in
                let active = selectedSection == item
                Button {
                    if reduceMotion {
                        selectedSection = item
                    } else {
                        withAnimation(MBMotion.snappy) { selectedSection = item }
                    }
                    if item == .logs { model.logsExpanded = true }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13.5, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? Paint.blue : Paint.secondary)
                            .frame(width: 17, alignment: .center)
                        Text(item.title)
                            .font(.system(size: 13, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? Paint.ink : Paint.secondary)
                        Spacer(minLength: 4)
                        if item == .appleAccount && !model.wrapperReady {
                            Circle().fill(Paint.amber).frame(width: 6, height: 6)
                        } else if item == .components && model.componentsMissing {
                            Circle().fill(Paint.red).frame(width: 6, height: 6)
                        } else if item == .logs && !model.logs.isEmpty {
                            Text("\(model.logs.count)")
                                .font(.system(size: 10.5, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(Paint.tertiary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background {
                        if active {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(Paint.line, lineWidth: 0.75)
                                )
                                .shadow(color: .black.opacity(0.03), radius: 2, y: 1)
                                .matchedGeometryEffect(id: "settingsSubPill", in: settingsNavNamespace)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Section Switcher

    @ViewBuilder
    private var sectionContent: some View {
        switch selectedSection {
        case .appleAccount: appleAccountSection
        case .neteaseAccount: neteaseAccountSection
        case .quality: qualitySection
        case .files: filesSection
        case .components: componentsSection
        case .logs: logsSection
        case .maintenance: maintenanceSection
        case .about: aboutSection
        }
    }

    // MARK: - 1. Apple 账号

    private var appleAccountSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "person.crop.circle", title: "Apple 账号")

            VStack(spacing: 0) {
                MBFormRow(
                    title: "服务状态",
                    subtitle: model.wrapperReady
                        ? "已完成账号授权，随时可匹配并下载 Apple Music 无损音源。"
                        : model.connectionDetail
                ) {
                    MBStatusPill(
                        text: model.wrapperReady ? "已就绪" : (model.wrapperStarting ? "启动中…" : (model.appleServiceSeenReady ? "待机就绪" : "未登录")),
                        tone: model.wrapperReady ? .success : ((model.wrapperStarting || model.appleServiceSeenReady) ? .active : .warning)
                    )
                }

                MBHairline()

                MBFormRow(
                    title: "账号登录",
                    subtitle: "点击后会打开独立登录窗口，账号、密码与验证码仅直接提交给 Apple，本应用不记录任何凭据。"
                ) {
                    HStack(spacing: 8) {
                        Button("检查状态") { Task { await model.checkService() } }
                            .buttonStyle(MBSecondaryButtonStyle())
                            .disabled(model.checkingService || model.clearingAppleLogin)
                        Button("登录 Apple 账号") { model.openAppleLogin() }
                            .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 13))
                            .disabled(model.clearingAppleLogin)
                    }
                }

                MBHairline()

                MBFormRow(
                    title: "退出登录 / 清除登录数据",
                    subtitle: "清除本地 Apple 登录盘与会话缓存以彻底切换账号或修复假会话；已下载曲库与配置均保留。"
                ) {
                    Button(model.clearingAppleLogin ? "正在清除…" : "清除登录数据") {
                        model.clearAppleLoginData()
                    }
                    .buttonStyle(MBSecondaryButtonStyle())
                    .disabled(model.clearingAppleLogin || model.busy || model.importing)
                }

                if let note = model.appleLoginNote {
                    MBHairline()
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(Paint.blue)
                            .padding(.top, 1)
                        Text(note)
                            .font(.system(size: 12))
                            .foregroundStyle(Paint.ink)
                            .lineSpacing(3)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 13)
                    .background(Paint.blue.opacity(0.045))
                }
            }
            .cardSurface()

            MBSectionHeading(icon: "shippingbox", title: "运行组件")
                .padding(.top, 6)

            VStack(spacing: 0) {
                MBFormRow(
                    title: model.componentsMissing ? "缺少本地运行组件" : "运行组件已就绪",
                    subtitle: model.provisioning
                        ? (model.appleLoginNote ?? "正在下载组件包…")
                        : (model.componentsMissing
                           ? "自包含组件包（无需 Homebrew），支持断点续传与 SHA-256 校验。"
                           : "组件完整；服务更新时可随时重新安装。")
                ) {
                    HStack(spacing: 8) {
                        if model.provisioning {
                            Button("暂停") { model.cancelProvisioning() }
                                .buttonStyle(MBSecondaryButtonStyle())
                        } else {
                            Button(model.hasComponentResumeData ? "继续断点续传" : (model.componentsMissing ? "一键下载组件" : "重新安装组件")) {
                                model.provisionComponents()
                            }
                            .buttonStyle(MBSecondaryButtonStyle())
                        }
                    }
                }
                if model.provisioning {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.065))
                            Capsule()
                                .fill(Paint.blue)
                                .frame(width: proxy.size.width * min(1, max(0.02, model.provisionProgress)))
                        }
                    }
                    .frame(height: 5)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 14)
                }
            }
            .cardSurface()
        }
    }

    // MARK: - 2. 网易云账号

    private var neteaseAccountSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "music.note.list", title: "网易云账号")

            VStack(spacing: 0) {
                if let name = model.neteaseNickname {
                    MBFormRow(
                        title: name,
                        subtitle: model.neteaseIsVIP
                            ? "黑胶 VIP 账号，支持直下付费与无损曲目；登录态仅保存在本机。"
                            : "普通账号，支持免费曲目直下；登录态仅保存在本机。"
                    ) {
                        HStack(spacing: 10) {
                            MBStatusPill(
                                text: model.neteaseIsVIP ? "黑胶 VIP" : "已登录",
                                tone: .success
                            )
                            Button("退出登录") { model.logoutNetease() }
                                .buttonStyle(MBSecondaryButtonStyle(destructive: true))
                        }
                    }
                } else {
                    MBFormRow(
                        title: "未登录网易云账号",
                        subtitle: "登录后可用于网易云优先直下或在 Apple Music 缺曲时自动补下，凭据仅保存在本机。"
                    ) {
                        Button("扫码登录") { model.startNeteaseLogin() }
                            .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 14))
                    }
                }

                if let qr = model.neteaseQRImage {
                    MBHairline()
                    HStack(spacing: 20) {
                        Image(nsImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 142, height: 142)
                            .padding(8)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Paint.line, lineWidth: 0.75)
                            )

                        VStack(alignment: .leading, spacing: 8) {
                            Text("使用网易云音乐 App 扫码登录")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Paint.ink)
                            Text(model.neteaseLoginPhaseText)
                                .font(.system(size: 12))
                                .foregroundStyle(Paint.secondary)
                                .lineSpacing(3)
                            Button("取消扫码") { model.cancelNeteaseLogin() }
                                .buttonStyle(MBSecondaryButtonStyle())
                                .padding(.top, 4)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(18)
                }
            }
            .cardSurface()
        }
    }

    // MARK: - 3. 音质与通道

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "waveform", title: "音质与通道")

            VStack(spacing: 0) {
                MBFormRow(
                    title: "首选下载音质",
                    subtitle: "推荐选择无损（ALAC 48 kHz 封顶），兼顾高保真与 iPod Classic 原生兼容。"
                ) {
                    Picker("", selection: $model.quality) {
                        ForEach(AudioQuality.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200)
                }

                MBHairline()

                MBFormRow(
                    title: "下载通道优先级",
                    subtitle: "选择「网易云优先」时将按原歌单 ID 直下，未命中的曲目自动回落至 Apple Music 匹配。"
                ) {
                    Picker("", selection: $model.downloadStrategy) {
                        Text("Apple Music 优先").tag(DownloadStrategy.appleFirst)
                        Text("网易云音乐优先").tag(DownloadStrategy.neteaseFirst)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200)
                }

                MBHairline()

                MBFormRow(
                    title: "Apple 缺曲时启用网易云补下",
                    subtitle: "当 Apple Music 曲库无货时自动尝试网易云原曲补齐，实际来源会完整记入账本与日志。"
                ) {
                    Toggle("", isOn: $model.fallbackEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Paint.blue)
                }
            }
            .disabled(model.busy || model.importing)
            .cardSurface()
        }
    }

    // MARK: - 4. 封面与文件

    private var filesSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "photo.on.rectangle", title: "封面与文件")

            VStack(spacing: 0) {
                MBFormRow(
                    title: "嵌入原始专辑封面",
                    subtitle: "下载音频时保留原始高分辨率专辑封面图。"
                ) {
                    Toggle("", isOn: $model.originalCover)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Paint.blue)
                }

                MBHairline()

                MBFormRow(
                    title: "iPod 封面统一压缩至 256px",
                    subtitle: "导入时将同名封面压缩为 256×256；Rockbox 需在主题设置中开启「优先图片文件」。"
                ) {
                    Toggle("", isOn: $model.ipodCover256)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(Paint.blue)
                }
            }
            .disabled(model.busy || model.importing)
            .cardSurface()

            MBSectionHeading(icon: "folder", title: "本地目录与导出")
                .padding(.top, 6)

            VStack(spacing: 0) {
                MBFormRow(
                    title: "下载与曲库根目录",
                    subtitle: model.root.path
                ) {
                    Button("在访达中显示") { NSWorkspace.shared.open(model.root) }
                        .buttonStyle(MBSecondaryButtonStyle())
                }

                MBHairline()

                MBFormRow(
                    title: "导出当前歌单到文件夹",
                    subtitle: model.selectedPlaylist == nil
                        ? "当前暂无已载入的歌单，完成一次下载后可在此导出。"
                        : "将当前歌单音频整洁复制到指定本地文件夹。"
                ) {
                    Button("导出歌单…") { model.exportCurrentPlaylist() }
                        .buttonStyle(MBSecondaryButtonStyle())
                        .disabled(model.selectedPlaylist == nil || model.busy || model.importing)
                }
            }
            .cardSurface()
        }
    }

    // MARK: - 5. 组件与服务

    private var componentsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "shippingbox", title: "组件与服务")

            VStack(spacing: 0) {
                MBFormRow(
                    title: "本地下载服务",
                    subtitle: model.connectionDetail
                ) {
                    HStack(spacing: 10) {
                        MBStatusPill(
                            text: model.wrapperReady ? "在线" : "未就绪",
                            tone: model.wrapperReady ? .success : .neutral
                        )
                        Button("检查连接") { Task { await model.checkService() } }
                            .buttonStyle(MBSecondaryButtonStyle())
                            .disabled(model.checkingService)
                    }
                }

                MBHairline()

                MBFormRow(
                    title: "运行组件包",
                    subtitle: model.componentsMissing
                        ? "尚未备齐运行组件，点击右侧按钮将自动下载并校验完整性（含下载引擎与原生写入引擎 podkit）。"
                        : (model.podkitMissing
                           ? "缺少原生写入引擎（podkit），点击右侧按钮可一键补齐（自动保留 Apple 登录态与本地曲库）。"
                           : (model.componentsOutdated
                              ? "当前组件版本（\(model.installedComponentVersion ?? "未知/旧版")）与预期（\(BridgeModel.expectedComponentPackVersion)）不一致，建议点击右侧一键重装。"
                              : "组件已就绪（\(BridgeModel.expectedComponentPackVersion)）；如遇服务更新或密钥轮换，可随时重新安装最新组件包。"))
                ) {
                    Button(model.provisioning ? "正在备齐…" : (model.componentsMissing ? "一键备齐组件" : (model.podkitMissing ? "一键补齐组件" : (model.componentsOutdated ? "一键更新组件" : "重新安装组件")))) {
                        model.provisionComponents()
                    }
                    .buttonStyle(MBSecondaryButtonStyle())
                    .disabled(model.provisioning)
                }
            }
            .cardSurface()

            MBSectionHeading(icon: "stethoscope", title: "引擎环境自检")
                .padding(.top, 6)

            VStack(spacing: 0) {
                MBFormRow(
                    title: "下载引擎（amdl + wrapper）",
                    subtitle: model.componentsOutdated && !model.podkitMissing
                        ? "已安装版本：\(model.installedComponentVersion ?? "未知/旧版") · 预期：\(BridgeModel.expectedComponentPackVersion)"
                        : "由组件包自动配置（\(model.installedComponentVersion ?? BridgeModel.expectedComponentPackVersion)）"
                ) {
                    MBStatusPill(
                        text: model.componentsMissing ? "缺失" : (model.componentsOutdated && !model.podkitMissing ? "需更新" : "就绪"),
                        tone: model.componentsMissing ? .danger : (model.componentsOutdated && !model.podkitMissing ? .warning : .success)
                    )
                }
                MBHairline()
                MBFormRow(title: "原生曲库脚本（native_library.cjs）", subtitle: "随应用内置分发") {
                    MBStatusPill(text: model.nativeHelperBundled ? "就绪" : "缺失", tone: model.nativeHelperBundled ? .success : .danger)
                }
                MBHairline()
                MBFormRow(
                    title: "原生写入引擎（podkit）",
                    subtitle: model.podkitAvailable
                        ? "仅原生 iPod 曲库导入需要，已随组件包就绪（podkit 0.6.0）"
                        : "随运行组件包一并安装（自动保留登录态与曲库）；Rockbox 导入不受影响"
                ) {
                    HStack(spacing: 8) {
                        MBStatusPill(
                            text: model.podkitAvailable ? "已安装" : "未安装",
                            tone: model.podkitAvailable ? .success : .warning
                        )
                        if !model.podkitAvailable {
                            Button(model.provisioning ? "正在补齐…" : "一键补齐") {
                                model.provisionComponents()
                            }
                            .buttonStyle(MBSecondaryButtonStyle())
                            .disabled(model.provisioning)
                        }
                    }
                }
                MBHairline()
                MBFormRow(
                    title: "音频处理工具（ffmpeg）",
                    subtitle: model.installingFFmpeg
                        ? (model.ffmpegInstallNote ?? "正在下载并安装独立轻量包 ffmpeg…")
                        : (model.ffmpegAvailable
                           ? "原生 iPod 导入（podkit）、封面压图与无损转换均已就绪"
                           : (model.ffmpegInstallNote ?? "原生 iPod 导入（podkit）与封面/格式转换均需要 ffmpeg；点右侧一键安装独立轻量包（无需 Homebrew）。"))
                ) {
                    HStack(spacing: 8) {
                        MBStatusPill(
                            text: model.ffmpegAvailable ? "已安装" : "未安装",
                            tone: model.ffmpegAvailable ? .success : .warning
                        )
                        if !model.ffmpegAvailable {
                            Button(model.installingFFmpeg ? "正在安装…" : "一键安装 ffmpeg") {
                                model.installFFmpegPack()
                            }
                            .buttonStyle(MBSecondaryButtonStyle())
                            .disabled(model.installingFFmpeg || model.provisioning)
                        }
                    }
                }
            }
            .cardSurface()
        }
    }

    // MARK: - 6. 运行日志

    private var logsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "clock.arrow.circlepath", title: "运行日志", detail: "共 \(model.logs.count) 条记录")

            VStack(spacing: 0) {
                MBFormRow(
                    title: "诊断记录",
                    subtitle: "实时记录歌单解析、下载匹配、每首开始/失败/重试与终局，重启后保留上次关键记录，不含账号敏感信息。"
                ) {
                    HStack(spacing: 8) {
                        Button("清空日志") {
                            model.clearLogs()
                        }
                        .buttonStyle(MBSecondaryButtonStyle())
                        .disabled(model.logs.isEmpty)
                        Button(copiedLogs ? "已复制" : "复制全部日志") {
                            let text = model.logs.joined(separator: "\n")
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            copiedLogs = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { copiedLogs = false }
                        }
                        .buttonStyle(MBSecondaryButtonStyle())
                        .disabled(model.logs.isEmpty)
                    }
                }

                MBHairline()

                if model.logs.isEmpty {
                    Text("当前会话尚未产生运行日志。")
                        .font(.system(size: 12))
                        .foregroundStyle(Paint.tertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(18)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 7) {
                            ForEach(Array(model.logs.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(Paint.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(16)
                    }
                    .frame(minHeight: 280, maxHeight: 420)
                    .background(SurfacePalette.subSidebar.opacity(0.65))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .cardSurface()
        }
    }

    // MARK: - 7. 设备维护

    private var maintenanceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "wrench.and.screwdriver", title: "设备维护")

            VStack(spacing: 0) {
                MBFormRow(
                    title: "重建 Rockbox 媒体库",
                    subtitle: "清除旧专辑索引以修复错乱条目。操作前会自动备份旧索引，所有音乐文件保持不动；完成后需在 iPod「数据库」菜单重新初始化。",
                    destructive: true
                ) {
                    Button("重建媒体库") { model.rebuildMediaLibrary() }
                        .buttonStyle(MBSecondaryButtonStyle(destructive: true))
                        .disabled(!model.canImport || model.device?.isRockbox != true || model.busy || model.importing)
                }
            }
            .cardSurface()
        }
    }

    // MARK: - 8. 关于

    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            MBSectionHeading(icon: "info.circle", title: "关于 Music Bridge")

            VStack(spacing: 0) {
                MBKeyValueRow(label: "应用名称", value: "Music Bridge")
                MBHairline()
                MBKeyValueRow(label: "当前版本", value: appVersion, monospaced: true)
                MBHairline()
                MBKeyValueRow(label: "数据目录", value: model.root.path, monospaced: true)
                MBHairline()
                MBFormRow(
                    title: "开源仓库与使用说明",
                    subtitle: "查看更新记录、设备兼容表与常见问题。"
                ) {
                    Button("打开 GitHub") {
                        if let url = URL(string: "https://github.com/ZexinLiu725/music-bridge") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(MBSecondaryButtonStyle())
                }
            }
            .cardSurface()
        }
    }

    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? ""
        return build.isEmpty ? short : "v\(short) · Build \(build)"
    }
}

/// Shared disclosure header used by collapsible sections across pages.
struct DisclosureHeaderRow: View {
    let title: String
    let detail: String
    let expanded: Bool
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                Spacer()
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paint.secondary)
                    .contentTransition(.opacity)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: detail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Paint.tertiary)
                    .padding(.leading, 4)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: expanded)
            }
            .padding(.horizontal, 18)
            .frame(height: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(expanded ? "已展开" : "已收起")
    }
}
