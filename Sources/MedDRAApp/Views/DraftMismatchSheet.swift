import MedDRACore
import SwiftUI

struct DraftMismatchSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState
    let context: DraftMismatchContext
    @State private var isSwitching = false
    @State private var showSignatureDetail = false

    private var mismatch: DraftMismatch { context.mismatch }
    private var isVersionMismatch: Bool { context.isVersionMismatch }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SeverityBadge(
                    severity: .p0,
                    text: isVersionMismatch ? "词典版本不匹配" : "词典源文件已变更",
                    icon: "exclamationmark.triangle.fill"
                )
                Text("无法直接恢复旧审阅决定")
                    .font(AppPalette.titleFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)
                Spacer()
                GhostActionButton(icon: "xmark", help: "关闭") { dismiss() }
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            VStack(alignment: .leading, spacing: 12) {
                if !isVersionMismatch {
                    let p1 = palette.semantic(.p1)
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(p1.fg)
                            .padding(.top, 1)
                        Text("草稿与当前工作站均为 MedDRA \(mismatch.currentVersion)，但源词典文件签名已更新，无法自动沿用旧审阅决定。请保留原话重新审阅，或切回原词典文件后再载入。")
                            .font(AppPalette.compactFont())
                            .foregroundStyle(palette.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p1.bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                            .strokeBorder(p1.border, lineWidth: 0.85)
                    )
                }

                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        compareRow(label: "草稿源文件", value: mismatch.pack.sourceFilename)
                        compareRow(label: "草稿绑定版本", value: "MedDRA \(mismatch.pack.dictionaryVersion)")
                        compareRow(label: "当前活动版本", value: "MedDRA \(mismatch.currentVersion)")
                        Button {
                            withAnimation(.easeOut(duration: 0.14)) { showSignatureDetail.toggle() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: showSignatureDetail ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text("词典包文件已更新（点击\(showSignatureDetail ? "收起" : "查看")校验详情）")
                                    .font(AppPalette.microFont(weight: .medium))
                            }
                            .foregroundStyle(palette.textAccent)
                        }
                        .buttonStyle(.plain)
                        if showSignatureDetail {
                            Text("草稿校验值：\(String(mismatch.pack.sourceSignature.prefix(12)))… · 当前校验值：\(String(mismatch.currentSignature.prefix(12)))…")
                                .font(AppPalette.codeFont(size: 10.5))
                                .foregroundStyle(palette.inkMuted)
                        }
                        compareRow(label: "包含记录", value: "\(mismatch.pack.terms.count) 条唯一术语 · \(mismatch.decisionsPreview.filter { $0.state != .pending }.count) 条已有人工决定")
                    }
                    .padding(12)
                }

                Text("已有审阅决定预览（不会自动套用至当前版本）：")
                    .font(AppPalette.compactFont(weight: .semibold))
                    .foregroundStyle(palette.inkPrimary)

                DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let termMap = Dictionary(uniqueKeysWithValues: mismatch.pack.terms.map { ($0.id, $0) })
                            let previewItems = Array(mismatch.decisionsPreview.prefix(60))
                            ForEach(Array(previewItems.enumerated()), id: \.element.termID) { idx, decision in
                                HStack(spacing: 8) {
                                    SeverityBadge(severity: decision.state.severity, text: decision.state.shortLabelZh)
                                    Text(termMap[decision.termID]?.rawTerm ?? "（原话已缺失）")
                                        .font(AppPalette.compactFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    if let code = decision.lltCode {
                                        Text("LLT \(String(code))")
                                            .font(AppPalette.codeFont(size: 11))
                                            .foregroundStyle(palette.inkMuted)
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                if idx < previewItems.count - 1 {
                                    Divider().overlay(palette.borderSubtle)
                                }
                            }
                        }
                    }
                }
                .frame(height: 186)
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            HStack(spacing: 10) {
                SecondaryActionButton(title: "取消", form: true) {
                    appState.coding.draftMismatch = nil
                    dismiss()
                }
                Spacer()
                if isVersionMismatch {
                    SecondaryActionButton(title: "保留原话重新编码", form: true, tint: palette.semantic(.p1).fg) {
                        Task {
                            await appState.restartFromMismatchDraft(mismatch.pack)
                            dismiss()
                        }
                    }
                    PrimaryActionButton(
                        title: isSwitching ? "切换中…" : "切回 MedDRA \(mismatch.pack.dictionaryVersion)",
                        icon: "arrow.uturn.backward",
                        form: true,
                        isEnabled: !isSwitching
                    ) {
                        isSwitching = true
                        Task {
                            let reloaded = await appState.switchBackAndReloadDraft(context)
                            isSwitching = false
                            if reloaded {
                                dismiss()
                            }
                        }
                    }
                } else {
                    PrimaryActionButton(
                        title: "保留原话重新编码",
                        icon: "arrow.clockwise",
                        form: true
                    ) {
                        Task {
                            await appState.restartFromMismatchDraft(mismatch.pack)
                            dismiss()
                        }
                    }
                }
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 660, height: isVersionMismatch ? 500 : 540)
        .background(palette.canvas)
    }

    private func compareRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkMuted)
                .frame(width: 100, alignment: .leading)
            Text(value)
                .font(AppPalette.codeFont(size: 12, weight: .medium))
                .foregroundStyle(palette.inkPrimary)
                .lineLimit(1)
            Spacer()
        }
    }
}
