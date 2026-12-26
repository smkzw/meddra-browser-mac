import AppKit
import MedDRACore
import SwiftUI

/// Shared document switcher pill for Batch Coding and Coding Audit headers.
struct DocumentSwitcherCapsule: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState
    let kind: SessionKind
    let filename: String
    let itemCount: Int
    let isDirty: Bool
    let isLocked: Bool
    let sourceURL: URL?
    var subtitleOverride: String? = nil
    let onOpenNew: () -> Void
    let onReconfigureMapping: (() -> Void)?
    let onCloseCurrent: () -> Void
    @State private var hovering = false

    private var dotColor: Color {
        if isLocked { return palette.semantic(.p0).fg }
        if isDirty { return palette.semantic(.p2).fg }
        return palette.semantic(.ok).fg
    }

    private var activeID: UUID? {
        appState.taskShelf.active[kind]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: AppPalette.toolbarControlRadius, style: .continuous)
        CleanDropdownButton {
            Button {
                onOpenNew()
            } label: {
                Label("打开新清单…   ⌘I", systemImage: "doc.badge.plus")
            }

            if kind == .coding {
                Button {
                    appState.openDraftPack()
                } label: {
                    Label("载入审阅草稿…", systemImage: "doc.badge.clock")
                }
            }

            Divider()

            if !appState.recentSessionFiles.isEmpty {
                Section("近期任务（本次会话 · 最多 5 份）") {
                    ForEach(appState.recentSessionFiles) { file in
                        let isCurrent = file.id == activeID
                        let dirtyTag = file.isDirty ? " · 未保存" : ""
                        Button {
                            appState.switchToRecentSession(id: file.id)
                        } label: {
                            HStack {
                                Text("\(file.filename) · \(file.itemCount) 条 · v\(file.dictionaryVersion)\(dirtyTag)")
                                if isCurrent {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                Divider()
            }

            Button {
                onReconfigureMapping?()
            } label: {
                Label("重新配置列映射…", systemImage: "slider.horizontal.3")
            }
            .disabled(sourceURL == nil || onReconfigureMapping == nil)

            Button {
                if let sourceURL {
                    NSWorkspace.shared.activateFileViewerSelecting([sourceURL])
                }
            } label: {
                Label("在访达中显示源文件", systemImage: "folder")
            }
            .disabled(sourceURL == nil)

            Divider()

            Button(role: .destructive) {
                onCloseCurrent()
            } label: {
                Label("关闭当前文件", systemImage: "xmark.circle")
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                Text(filename)
                    .font(AppPalette.compactFont(weight: .medium))
                    .foregroundStyle(palette.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 210, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                Text(subtitleOverride ?? "· \(itemCount) 条")
                    .font(AppPalette.codeFont(size: 11))
                    .foregroundStyle(palette.inkMuted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(palette.inkMuted)
            }
            .padding(.horizontal, 10)
            .frame(height: AppPalette.toolbarControlHeight)
            .background(hovering ? palette.rowHover : palette.dataSurface, in: shape)
            .overlay(
                shape.strokeBorder(hovering ? palette.primary.opacity(0.45) : palette.borderStrong, lineWidth: 0.85)
            )
        }
        .onHover { hovering = $0 }
        .help("点击切换近期任务、打开新清单或关闭当前文件")
        .accessibilityIdentifier(kind == .coding ? "coding.documentSwitcher" : "audit.documentSwitcher")
    }
}

/// In-place post-export transition card keeping the workflow smooth without flashing a transient toast.
struct ExportCompletionCard: View {
    @Environment(\.palette) private var palette
    let receipt: ExportReceipt
    let isPartialScope: Bool
    let onContinueReview: () -> Void
    let onImportNext: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(palette.semantic(.ok).bg)
                        .frame(width: 34, height: 34)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.semantic(.ok).fg)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("导出完成")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text(receipt.directory.lastPathComponent)
                        .font(AppPalette.codeFont(size: 11.5))
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "继续审阅", action: onContinueReview)
            }

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 8) {
                    if receipt.kind == .coding {
                        summaryRow("正式编码 (coded.csv)", "\(receipt.formalCount) 处", color: palette.inkPrimary)
                        summaryRow(
                            "异常与待质疑 (exceptions.csv)",
                            "\(receipt.exceptionCount) 处" + (receipt.queryCount > 0 ? "（含待质疑 \(receipt.queryCount) 处）" : ""),
                            color: receipt.exceptionCount > 0 ? palette.semantic(.p1).fg : palette.inkMuted
                        )
                        if receipt.ignoredCount > 0 {
                            summaryRow("已忽略 (ignored.csv)", "\(receipt.ignoredCount) 处", color: palette.inkMuted)
                        }
                    } else {
                        summaryRow("审核报告 (audit_report.csv)", "\(receipt.formalCount) 行", color: palette.inkPrimary)
                        summaryRow(
                            "待处置异常",
                            "\(receipt.exceptionCount) 行",
                            color: receipt.exceptionCount > 0 ? palette.semantic(.p1).fg : palette.inkMuted
                        )
                        summaryRow(
                            "待质疑 (queries.csv)",
                            "\(receipt.queryCount) 行",
                            color: receipt.queryCount > 0 ? palette.semantic(.p2).fg : palette.inkMuted
                        )
                    }
                }
                .padding(14)
            }

            if isPartialScope {
                Text("仅导出了当前筛选或选中范围；导出全部结果或保存草稿后将解除未保存提示。")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            } else {
                Text("导出目录已写入并核对完毕，可直接前往访达查看或继续导入下一份清单。")
                    .font(AppPalette.compactFont())
                    .foregroundStyle(palette.inkMuted)
            }

            HStack(spacing: 8) {
                GhostActionButton("在访达中显示", icon: "folder", compact: false) {
                    NSWorkspace.shared.activateFileViewerSelecting([receipt.directory])
                }
                Spacer()
                SecondaryActionButton(title: "继续审阅当前文件", form: true, action: onContinueReview)
                PrimaryActionButton(title: "导入下一份清单…", icon: "doc.badge.plus", form: true, action: onImportNext)
                    .accessibilityIdentifier("export.importNextButton")
            }
        }
        .accessibilityIdentifier("export.completionCard")
    }

    private func summaryRow(_ label: String, _ value: String, color: Color) -> some View {
        HStack {
            Text(label)
                .font(AppPalette.bodyFont(weight: .medium))
                .foregroundStyle(palette.inkBody)
            Spacer()
            Text(value)
                .font(AppPalette.codeFont(size: 12, weight: .semibold))
                .foregroundStyle(color)
        }
    }
}

/// Pure clinical Excel (.xlsx) export completion card with Finder reveal and direct open.
struct ExcelExportCompletionCard: View {
    @Environment(\.palette) private var palette
    let receipt: ExcelExportReceipt
    let onContinueReview: () -> Void
    let onImportNext: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(palette.semantic(.ok).bg)
                        .frame(width: 34, height: 34)
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(palette.semantic(.ok).fg)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("编码 Excel 导出完成")
                        .font(AppPalette.titleFont(weight: .semibold))
                        .foregroundStyle(palette.inkPrimary)
                    Text(receipt.url.lastPathComponent)
                        .font(AppPalette.codeFont(size: 11.5))
                        .foregroundStyle(palette.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                GhostActionButton(icon: "xmark", help: "继续审阅", action: onContinueReview)
            }

            DataReadingSurface(cornerRadius: AppPalette.radiusMD, subtle: true) {
                VStack(alignment: .leading, spacing: 8) {
                    row("写入工作表", "\(receipt.sheetCount) 张", color: palette.inkPrimary)
                    row("已回填编码行", "\(receipt.codedRows) 行", color: palette.semantic(.ok).fg)
                    row("未编码留空行", "\(receipt.blankRows) 行", color: receipt.blankRows > 0 ? palette.semantic(.p2).fg : palette.inkMuted)
                }
                .padding(14)
            }

            Text(receipt.generatedFromText
                 ? "已从原纯文本表格生成标准排版 Excel，保留全部原始列并在最右侧追加 6 个纯临床编码列。"
                 : "已基于原 Excel 副本写入，保留全部工作表结构、样式与公式，并在编码表最右侧追加 6 个纯临床编码列。")
                .font(AppPalette.compactFont())
                .foregroundStyle(palette.inkMuted)

            HStack(spacing: 8) {
                GhostActionButton("在访达中显示", icon: "folder", compact: false) {
                    NSWorkspace.shared.activateFileViewerSelecting([receipt.url])
                }
                SecondaryActionButton(title: "直接打开查看", icon: "arrow.up.right.square", form: true) {
                    NSWorkspace.shared.open(receipt.url)
                }
                Spacer()
                SecondaryActionButton(title: "继续审阅", form: true, action: onContinueReview)
                PrimaryActionButton(title: "导入下一份清单…", icon: "doc.badge.plus", form: true, action: onImportNext)
            }
        }
        .accessibilityIdentifier("export.excelCompletionCard")
    }

    private func row(_ label: String, _ value: String, color: Color) -> some View {
        HStack {
            Text(label)
                .font(AppPalette.bodyFont(weight: .medium))
                .foregroundStyle(palette.inkBody)
            Spacer()
            Text(value)
                .font(AppPalette.codeFont(size: 12, weight: .semibold))
                .foregroundStyle(color)
        }
    }
}

/// Compact in-memory recent tasks list rendered beneath empty drop-zone cards.
struct RecentTasksEmptyCard: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    var body: some View {
        if !appState.recentSessionFiles.isEmpty {
            DataReadingSurface(cornerRadius: AppPalette.radiusMD) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("近期任务（本次会话）")
                            .font(AppPalette.compactFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Spacer()
                        Text("仅驻留内存，关闭应用即清除")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(palette.dataSubtle)

                    Divider().overlay(palette.borderSubtle)

                    ForEach(Array(appState.recentSessionFiles.enumerated()), id: \.element.id) { idx, file in
                        Button {
                            appState.switchToRecentSession(id: file.id)
                        } label: {
                            HStack(spacing: 8) {
                                SeverityBadge(
                                    severity: file.kind == .coding ? .p3 : .ok,
                                    text: file.kind == .coding ? "批量编码" : "编码审核"
                                )
                                Text(file.filename)
                                    .font(AppPalette.compactFont(weight: .semibold))
                                    .foregroundStyle(palette.inkPrimary)
                                    .lineLimit(1)
                                Text("\(file.itemCount) 条")
                                    .font(AppPalette.codeFont(size: 11))
                                    .foregroundStyle(palette.inkMuted)
                                Text("v\(file.dictionaryVersion)")
                                    .font(AppPalette.codeFont(size: 10.5))
                                    .foregroundStyle(palette.inkMuted)
                                if file.isDirty {
                                    SeverityBadge(severity: .p2, text: "未保存")
                                }
                                Spacer()
                                Text(file.openedAt, style: .time)
                                    .font(AppPalette.codeFont(size: 10.5))
                                    .foregroundStyle(palette.inkMuted)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(palette.inkMuted)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .contentShape(Rectangle())
                            .interactiveRowStyle(selected: false, cornerRadius: 0, baseBackground: palette.dataSurface)
                        }
                        .buttonStyle(.plain)
                        if idx < appState.recentSessionFiles.count - 1 {
                            Divider().overlay(palette.borderSubtle)
                        }
                    }
                }
            }
            .frame(width: 500)
        }
    }
}
