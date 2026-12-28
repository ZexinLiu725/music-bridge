import SwiftUI

struct RockboxPlanReview: View {
    let preview: RockboxImportPreview
    let confirm: () -> Void
    let cancel: () -> Void

    private var spaceInsufficient: Bool {
        guard let available = preview.device.availableBytes, available >= 0 else { return false }
        return preview.bytesNeeded > UInt64(available)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("确认 Rockbox 导入")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                Text("目标设备：\(preview.device.name)" + (preview.playlistName.map { " · 歌单：\($0)" } ?? ""))
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.secondary)
            }

            VStack(spacing: 0) {
                MBKeyValueRow(
                    label: "曲目概览",
                    value: "可处理 \(preview.ready.count) 首 · 已有 \(preview.items.filter { $0.status.hasPrefix("已有") }.count) 首 · 冲突 \(preview.items.filter { $0.status.hasPrefix("同名") }.count) 首 · 未匹配 \(preview.missing) 首",
                    valueColor: Paint.ink
                )
                MBHairline()
                MBKeyValueRow(
                    label: "预计空间",
                    value: ByteCountFormatter.string(fromByteCount: Int64(clamping: preview.bytesNeeded), countStyle: .file)
                        + (preview.device.availableBytes.map { "（设备可用 \(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file))）" } ?? "（可用空间未知）"),
                    valueColor: spaceInsufficient ? Paint.red : Paint.secondary
                )
            }
            .cardSurface()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(preview.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { MBHairline(inset: 14) }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.url.lastPathComponent)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Paint.ink)
                            Text(item.spec.map { spec in
                                "\(spec.codec.uppercased()) · \(spec.bits.map { "\($0) bit" } ?? "位深未知") · \(spec.rate) Hz · \(spec.channels) 声道"
                            } ?? "音频规格未知")
                                .font(.system(size: 11.5))
                                .foregroundStyle(Paint.secondary)
                            Text(item.status)
                                .font(.system(size: 11))
                                .foregroundStyle(Paint.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 130, maxHeight: 280)
            .cardSurface()

            VStack(alignment: .leading, spacing: 4) {
                Text("歌曲将原样复制至设备 Music 文件夹，不改动设备配置；导入完成后请在 Rockbox 中更新数据库。")
                if preview.playlistID != nil {
                    Text("全部曲目核对一致后自动生成 M3U8 歌单；如有未匹配或冲突则不覆盖完整歌单。")
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Paint.secondary)
            .lineSpacing(2)

            HStack {
                Button("取消", action: cancel)
                    .buttonStyle(MBSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("写入 \(preview.ready.count) 首歌曲", action: confirm)
                    .buttonStyle(MBPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.ready.isEmpty || spaceInsufficient)
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(SurfacePalette.window)
    }
}

struct NativeConversionReview: Sendable, Identifiable {
    let id = UUID()
    let plan: NativeImportPlan
    let imported: Int
    let existing: Int
    var pending: [NativeAudioItem] { plan.assessment?.pending ?? [] }
    var blocked: [NativeAudioItem] { plan.assessment?.blocked ?? [] }
}

enum NativeImportPresentation: Identifiable {
    case plan(NativeImportPlan), conversion(NativeConversionReview), initialize(NativeInitializationRequest)
    var id: String {
        switch self {
        case .plan(let p): return "plan-" + p.id.uuidString
        case .conversion(let r): return "conversion-" + r.id.uuidString
        case .initialize(let r): return "initialize-" + r.id.uuidString
        }
    }
}

struct NativePlanReview: View {
    @ObservedObject var model: BridgeModel
    let plan: NativeImportPlan
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("确认首轮原生导入")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                Text("\(plan.device.identity.title) · \(plan.device.identity.status)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.secondary)
            }

            VStack(spacing: 0) {
                MBKeyValueRow(label: "导入目标", value: plan.device.identity.importProfile?.name ?? "待确认", valueColor: Paint.ink)
                MBHairline()
                MBKeyValueRow(label: "预计变更", value: "新增 \(plan.summary.additions) 首 · 已有 \(plan.summary.existing) 首")
                if let assessment = plan.assessment {
                    MBHairline()
                    MBKeyValueRow(label: "首轮兼容", value: "同规格 ALAC \(assessment.sameSpecCount) 首 · 原有有损 \(assessment.lossyCount) 首")
                    MBHairline()
                    MBKeyValueRow(label: "其余曲目", value: "待选转换 \(assessment.pending.count) 首 · 无法确认 \(assessment.blocked.count) 首 · 未匹配 \(plan.missing) 首")
                }
            }
            .cardSurface()

            if let assessment = plan.assessment {
                DisclosureGroup("查看首轮兼容曲目与规格（\(assessment.ready.count) 首）") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(assessment.ready.enumerated()), id: \.element.id) { index, item in
                                if index > 0 { MBHairline(inset: 12) }
                                HStack(alignment: .center, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.url.lastPathComponent)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(Paint.ink)
                                        Text("\(item.spec?.description ?? "规格未知") · \(item.reason)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(Paint.secondary)
                                    }
                                    Spacer(minLength: 8)
                                    Button("显示原文件") { model.revealOriginal(item.url) }
                                        .buttonStyle(.link)
                                        .font(.system(size: 11.5))
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 190)
                    .cardSurface()
                    .padding(.top, 6)
                }
                .font(.system(size: 12.5, weight: .medium))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(IPodKnowledge.policyNote(for: plan.device.identity))
                if let playlist = plan.playlist {
                    Text("将自动维护播放列表「\(playlist.name)」，按源歌单顺序补齐已导入歌曲。")
                }
                Text("写入前自动备份数据库。首轮保持原始音频规格，待转换曲目在首轮结束后单独确认。")
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Paint.secondary)
            .lineSpacing(2)

            HStack {
                Button("取消", action: cancel)
                    .buttonStyle(MBSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("备份并导入兼容歌曲", action: confirm)
                    .buttonStyle(MBPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 580)
        .background(SurfacePalette.window)
    }
}

struct NativeConversionSelection: View {
    @ObservedObject var model: BridgeModel
    let review: NativeConversionReview
    let convert: (Set<String>) -> Void
    let skip: () -> Void
    private var selected: Set<String> { model.nativeSelectedIDs }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("选择需要转换的剩余曲目")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                Text("已新增 \(review.imported) 首 · 已有 \(review.existing) 首 · 待转换 \(review.pending.count) 首 · 无法确认 \(review.blocked.count) 首")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.secondary)
            }

            Text("将按目标机型规格生成兼容副本；降低位深或采样率会损失部分高频信息，本地原文件完整保留。")
                .font(.system(size: 12))
                .foregroundStyle(Paint.secondary)

            HStack(spacing: 8) {
                Button("全选待转换") { model.nativeSelectedIDs = Set(review.pending.map(\.id)) }
                    .buttonStyle(MBSecondaryButtonStyle(height: 28, horizontalPadding: 10))
                Button("取消全选") { model.nativeSelectedIDs = [] }
                    .buttonStyle(MBSecondaryButtonStyle(height: 28, horizontalPadding: 10))
                Spacer()
                if review.plan.missing > 0 {
                    Text("另有 \(review.plan.missing) 首未匹配")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Paint.secondary)
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(review.pending.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { MBHairline(inset: 14) }
                        Toggle(isOn: Binding(
                            get: { selected.contains(item.id) },
                            set: { on in
                                if on { model.nativeSelectedIDs.insert(item.id) }
                                else { model.nativeSelectedIDs.remove(item.id) }
                            }
                        )) {
                            HStack(alignment: .center, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(item.url.lastPathComponent)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundStyle(Paint.ink)
                                    Text((item.spec?.description ?? "规格未知") + " → " + (item.target?.description ?? "暂无目标"))
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(Paint.blue)
                                    Text(item.reason)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Paint.secondary)
                                }
                                Spacer(minLength: 8)
                                Button("在访达中显示") { model.revealOriginal(item.url) }
                                    .buttonStyle(.link)
                                    .font(.system(size: 11.5))
                            }
                        }
                        .toggleStyle(.checkbox)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                    ForEach(review.blocked) { item in
                        MBHairline(inset: 14)
                        VStack(alignment: .leading, spacing: 3) {
                            Label(item.url.lastPathComponent, systemImage: "exclamationmark.triangle")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Paint.amber)
                            Text(item.reason)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Paint.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 130, maxHeight: 300)
            .cardSurface()

            HStack {
                Button("本次跳过", action: skip)
                    .buttonStyle(MBSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("转换所选 \(selected.count) 首并导入") { convert(selected) }
                    .buttonStyle(MBPrimaryButtonStyle())
                    .disabled(selected.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 650)
        .background(SurfacePalette.window)
    }
}

struct NativeInitializationView: View {
    @ObservedObject var model: BridgeModel
    let request: NativeInitializationRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("建立原生音乐库")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Paint.ink)
                Text("\(request.device.identity.title) · \(request.device.identity.status)")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Paint.secondary)
            }

            VStack(spacing: 0) {
                MBFormRow(
                    title: "初始化机型",
                    subtitle: "请按核对后的真实硬件机型选择；不会覆盖已有原生数据库或 Rockbox 曲目。"
                ) {
                    Picker("", selection: $model.selectedProfileID) {
                        ForEach(IPodKnowledge.profiles.filter { profile in
                            profile.nativeWriterSupported
                                && (request.device.identity.profileID == profile.id
                                    || request.device.identity.allowsManualProfile(profile.id))
                        }) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 200)
                }

                MBHairline()

                HStack {
                    Toggle("已核对设备机型，确认按所选配置建立空原生曲库", isOn: $model.nativeInitializationAcknowledged)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12.5))
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
            }
            .cardSurface()

            Text("操作前会自动备份 iPod_Control 设备信息，仅创建空白曲库与封面目录，原有音乐文件完整保留。")
                .font(.system(size: 11.5))
                .foregroundStyle(Paint.secondary)

            HStack {
                Button("取消") { model.nativePresentation = nil }
                    .buttonStyle(MBSecondaryButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("备份并初始化") { model.initializeNativeLibrary(request) }
                    .buttonStyle(MBPrimaryButtonStyle())
                    .disabled(
                        !model.nativeInitializationAcknowledged
                            || !(request.device.identity.profileID == model.selectedProfileID
                                || request.device.identity.allowsManualProfile(model.selectedProfileID))
                    )
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(SurfacePalette.window)
    }
}

struct NativeTaskSummary: View {
    @ObservedObject var model: BridgeModel
    let task: NativeImportTask

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                MBSectionHeading(icon: "checklist", title: task.playlistName ?? "原生导入任务")
                MBStatusPill(text: task.stage, tone: task.writeVerified ? .success : .active)
            }

            HStack(spacing: 14) {
                Text("共 \(task.total) 首 · 兼容 \(task.compatible) 首 · 新增 \(task.imported) 首 · 已有 \(task.existing) 首")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Paint.ink)
                Spacer()
                if let count = task.playlistCount {
                    Text("播放列表回读：\(count) 首")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Paint.green)
                }
            }

            Text("待转换 \(task.pending) 首 · 无法确认 \(task.blocked) 首 · 未匹配 \(task.unmatched) 首 · 转换失败 \(task.conversionFailures) 首")
                .font(.system(size: 11.5))
                .foregroundStyle(Paint.secondary)

            DisclosureGroup("查看每首歌曲的规格与处理结果") {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(task.entries) { entry in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(entry.original.lastPathComponent) · \(entry.status)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Paint.ink)
                                Text("\(entry.sourceSpec) → \(entry.targetSpec)")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Paint.secondary)
                                Text(entry.detail)
                                    .font(.system(size: 11))
                                    .foregroundStyle(Paint.tertiary)
                                HStack(spacing: 12) {
                                    Button("显示原文件") { model.revealOriginal(entry.original) }
                                    if let converted = entry.converted {
                                        Button("显示兼容副本") { model.revealOriginal(converted) }
                                    }
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 11.5))
                            }
                            .padding(.vertical, 4)
                        }
                        ForEach(task.unmatchedSongs.indices, id: \.self) { index in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(task.unmatchedSongs[index].title) · \(task.unmatchedSongs[index].artist)")
                                    .font(.system(size: 12, weight: .medium))
                                Text("未找到唯一本地匹配，未用其他版本替换。")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Paint.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 8)
                }
                .frame(maxHeight: 240)
            }
            .font(.system(size: 12.5, weight: .medium))

            if let backup = task.backups.last {
                Button("在访达中打开曲库备份") { model.revealOriginal(backup) }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
            }

            if task.writeVerified {
                MBHairline(inset: 0)
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(task.ejected ? "已安全弹出" : "设备文件与数据库已核对") · \(task.playback)")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Paint.ink)

                    if task.playback == "待实机确认" {
                        Text("安全弹出后，请在 iPod 原生菜单检查歌单、封面与实际播放效果。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Paint.secondary)
                        HStack(spacing: 8) {
                            Button("安全弹出 iPod") { model.ejectNativeDevice() }
                                .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 12))
                                .disabled(!model.canEjectNative)
                            if model.canConfirmExternalEjection {
                                Button("已在系统弹出") { model.confirmExternalEjection() }
                                    .buttonStyle(MBSecondaryButtonStyle())
                            }
                            Button("播放正常") { model.recordNativePlayback(success: true) }
                                .buttonStyle(MBSecondaryButtonStyle())
                                .disabled(!task.ejected)
                            Button("遇到问题") { model.recordNativePlayback(success: false) }
                                .buttonStyle(MBSecondaryButtonStyle(destructive: true))
                                .disabled(!task.ejected)
                        }
                    }

                    if task.playback == "实机反馈有问题" {
                        TextField("记录具体现象，例如：歌单不显示、某首无法播放", text: $model.nativePlaybackIssue)
                            .textFieldStyle(.roundedBorder)
                        HStack(spacing: 8) {
                            Button("保存问题说明") { model.saveNativePlaybackIssue() }
                                .buttonStyle(MBSecondaryButtonStyle())
                            Button("问题已解决，确认正常") { model.recordNativePlayback(success: true) }
                                .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 12))
                        }
                    }

                    if !task.playbackIssue.isEmpty {
                        Text("问题记录：\(task.playbackIssue)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(Paint.secondary)
                    }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct IPodCompatibilityDetails: View {
    @ObservedObject var model: BridgeModel
    let device: IPodDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(device.identity.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Paint.ink)
            Text(device.identity.status)
                .font(.system(size: 12.5))
                .foregroundStyle(Paint.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("导入目标：" + (device.identity.importProfile?.name ?? "不可用"))
                    .font(.system(size: 12.5, weight: .medium))
                if let firmware = device.identity.firmware {
                    Text("固件标识：" + firmware).font(.system(size: 12))
                }
                ForEach(device.identity.evidence, id: \.self) {
                    Text($0).font(.system(size: 11.5)).foregroundStyle(Paint.secondary)
                }
                Text(device.identity.usbEvidence ?? "USB 信息暂不可用；未关联其他设备信息。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Paint.secondary)
            }

            Text("不凭容量推断代数；外壳 A1238 无法区分 Classic 各版本，USB 仅核对硬件家族。")
                .font(.system(size: 11.5))
                .foregroundStyle(Paint.tertiary)

            if device.identity.permitsNativeImport {
                Text(IPodKnowledge.policyNote(for: device.identity))
                    .font(.system(size: 12))
                    .foregroundStyle(Paint.ink)
            } else {
                Text("该身份暂不支持原生自动导入，Rockbox 导入路径不受影响。")
                    .font(.system(size: 12))
                    .foregroundStyle(Paint.secondary)
            }

            if device.identity.profileID == nil, !device.identity.conflict, device.volumeIdentifier != nil {
                MBHairline(inset: 0)
                Picker("补充机型", selection: $model.selectedProfileID) {
                    Text("请选择已核对的型号").tag("")
                    ForEach(IPodKnowledge.profiles.filter { device.identity.allowsManualProfile($0.id) }) {
                        Text($0.name).tag($0.id)
                    }
                }
                Text("手动确认仅作用于本次会话，不会覆盖原始检测记录。")
                    .font(.system(size: 11))
                    .foregroundStyle(Paint.secondary)
                Button("按所选型号确认") { model.confirmUserModel() }
                    .buttonStyle(MBPrimaryButtonStyle(height: 30, horizontalPadding: 12))
                    .disabled(!device.identity.allowsManualProfile(model.selectedProfileID) || model.busy || model.importing)
            }

            MBHairline(inset: 0)
            VStack(alignment: .leading, spacing: 5) {
                Link("Apple 机型识别资料", destination: URL(string: IPodKnowledge.identificationSource)!)
                Link("型号代码依据（libgpod）", destination: URL(string: IPodKnowledge.codeSource)!)
                Link("Classic 3G 官方格式资料", destination: URL(string: "https://support.apple.com/kb/SP572?locale=en_US")!)
            }
            .font(.system(size: 12))

            Text("知识库 \(IPodKnowledge.version) · 实机播放与 DAC 输出待验证")
                .font(.system(size: 11))
                .foregroundStyle(Paint.tertiary)
        }
        .padding(20)
        .frame(width: 420)
        .background(SurfacePalette.window)
    }
}
