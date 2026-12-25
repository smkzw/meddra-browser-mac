import SwiftUI

struct EmptyLibraryView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    var body: some View {
        VStack {
            Spacer()
            GlassSurface(.card, cornerRadius: AppPalette.radiusLG, shadowEnabled: true) {
                VStack(spacing: 18) {
                    BrandIconMark(size: 56)

                    VStack(spacing: 6) {
                        Text("MedDRA 原生智能编码工作站")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("本地只读解析 · 离线毫秒级检索 · 人工审阅确认机制")
                            .font(AppPalette.bodyFont())
                            .foregroundStyle(palette.inkMuted)
                    }

                    if appState.isBuildingIndex, let prog = appState.buildProgress {
                        VStack(spacing: 10) {
                            HStack {
                                Text(prog.stage)
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(palette.inkPrimary)
                                Spacer()
                                Text("\(Int(min(1, max(0, prog.fraction)) * 100))%")
                                    .font(AppPalette.codeFont(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.primary)
                            }
                            ProgressView(value: min(1, max(0, prog.fraction)))
                                .progressViewStyle(.linear)
                                .tint(palette.primary)
                            HStack {
                                Text((appState.pendingRelease ?? appState.selectedRelease).map { "正在构建 MedDRA \($0.version) 映射索引，原词典目录保持只读。" } ?? "")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                Spacer()
                                SecondaryActionButton(title: "取消构建", compact: true) {
                                    appState.cancelBuild()
                                }
                            }
                        }
                        .padding(14)
                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                        )
                    } else if appState.isScanning {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在只读扫描本地 MedDRA 词典目录…")
                                .font(AppPalette.bodyFont())
                                .foregroundStyle(palette.inkBody)
                        }
                        .padding(.vertical, 8)
                    } else {
                        if let error = appState.buildError {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(palette.semantic(.p0).fg)
                                Text(error)
                                    .font(AppPalette.compactFont())
                                    .foregroundStyle(palette.semantic(.p0).fg)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                            .background(palette.semantic(.p0).bg, in: RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: AppPalette.radiusSM, style: .continuous)
                                    .strokeBorder(palette.semantic(.p0).border, lineWidth: 1)
                            )
                        }

                        if !appState.releases.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("已发现本地版本（点击载入）：")
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(palette.inkMuted)
                                ForEach(appState.releases, id: \.sourceSignature) { rel in
                                    Button {
                                        appState.selectRelease(rel)
                                    } label: {
                                        HStack {
                                            Image(systemName: "books.vertical.fill")
                                                .foregroundStyle(palette.primary)
                                            Text("MedDRA \(rel.version)")
                                                .font(AppPalette.bodyFont(weight: .semibold))
                                                .foregroundStyle(palette.inkPrimary)
                                            SeverityBadge(
                                                severity: rel.isBilingual ? .ok : .p3,
                                                text: rel.isBilingual ? "中英双语" : "单语"
                                            )
                                            Spacer()
                                            Text("载入")
                                                .font(AppPalette.compactFont(weight: .medium))
                                                .foregroundStyle(palette.primary)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(palette.dataSurface, in: RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: AppPalette.radiusMD, style: .continuous)
                                                .strokeBorder(palette.borderSubtle, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        // Single primary CTA per view
                        PrimaryActionButton(
                            title: "选择本地 MedDRA 词典文件夹",
                            icon: "folder.badge.plus"
                        ) {
                            appState.chooseDictionaryFolders()
                        }
                        .padding(.top, 4)

                        Text("应用不自带 MedDRA 数据，运行时零联网；索引缓存独立保存在系统缓存目录，不会向词典原目录写入任何文件。")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkTertiary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 460)
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(width: 540)
            }
            Spacer()
        }
        .padding(AppPalette.outerPadding)
    }
}
