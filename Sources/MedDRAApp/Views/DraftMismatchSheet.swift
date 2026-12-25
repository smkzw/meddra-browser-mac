import MedDRACore
import SwiftUI

struct DraftMismatchSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    @Bindable var appState: AppState
    let context: DraftMismatchContext
    @State private var isSwitching = false

    private var mismatch: DraftMismatch { context.mismatch }
    private var isVersionMismatch: Bool { context.isVersionMismatch }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                SeverityBadge(
                    severity: .p0,
                    text: isVersionMismatch ? "词典版本不匹配" : "索引签名不匹配",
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
                DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                    VStack(alignment: .leading, spacing: 8) {
                        compareRow(label: "草稿源文件", value: mismatch.pack.sourceFilename)
                        compareRow(label: "草稿绑定版本", value: "MedDRA \(mismatch.pack.dictionaryVersion)（\(String(mismatch.pack.sourceSignature.prefix(12)))…）")
                        compareRow(label: "当前活动版本", value: "MedDRA \(mismatch.currentVersion)（\(String(mismatch.currentSignature.prefix(12)))…）")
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
                                    Text(termMap[decision.termID]?.rawTerm ?? decision.termID)
                                        .font(AppPalette.compactFont(weight: .medium))
                                        .foregroundStyle(palette.inkPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    if let code = decision.lltCode {
                                        Text("LLT \(code)")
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
                .frame(height: 200)
            }
            .padding(16)

            Divider().overlay(palette.borderSubtle)

            HStack(spacing: 10) {
                SecondaryActionButton(title: "取消") {
                    appState.coding.draftMismatch = nil
                    dismiss()
                }
                Spacer()
                SecondaryActionButton(title: "保留原话重新审阅（重置待审）", tint: palette.semantic(.p1).fg) {
                    Task {
                        await appState.restartFromMismatchDraft(mismatch.pack)
                        dismiss()
                    }
                }
                PrimaryActionButton(
                    title: isSwitching ? "切换并重载中…" : "切回 MedDRA \(mismatch.pack.dictionaryVersion)",
                    icon: "arrow.uturn.backward"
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
                .disabled(isSwitching)
            }
            .padding(14)
            .background(palette.dataSubtle)
        }
        .frame(width: 660, height: 480)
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
