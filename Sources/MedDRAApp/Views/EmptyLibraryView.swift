import MedDRACore
import SwiftUI

struct EmptyLibraryView: View {
    @Environment(\.palette) private var palette
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            // Persistent transparent header with always-visible light/dark toggle
            PageHeader {
                Color.clear.frame(width: 1, height: 1)
            } trailing: {
                HStack(spacing: 8) {
                    AppearanceSegmentedControl(appearance: appState.appearance) { next in
                        appState.setAppearance(next)
                    }
                    .frame(width: 108)
                    GhostActionButton(icon: "gearshape", compact: false, help: "设置 (⌘,)") {
                        appState.openRootSheet(.settings)
                    }
                }
            }

            Spacer()

            GlassSurface(.card, cornerRadius: AppPalette.radiusLG, shadowEnabled: true) {
                VStack(spacing: 18) {
                    BrandIconMark(size: 56)

                    VStack(spacing: 6) {
                        Text("MedDRA 智能编码")
                            .font(AppPalette.titleFont(weight: .semibold))
                            .foregroundStyle(palette.inkPrimary)
                        Text("本地词典离线检索与医学编码")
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
                                    .foregroundStyle(palette.textAccent)
                            }
                            ProgressView(value: min(1, max(0, prog.fraction)))
                                .progressViewStyle(.linear)
                                .tint(palette.primary)
                            HStack {
                                Text((appState.pendingRelease ?? appState.selectedRelease).map { "正在准备 MedDRA \($0.version) 索引" } ?? "")
                                    .font(AppPalette.microFont())
                                    .foregroundStyle(palette.inkMuted)
                                Spacer()
                                SecondaryActionButton(title: "取消", compact: true) {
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
                            ProgressView().controlSize(.small)
                            Text("正在扫描本地 MedDRA 词典目录…")
                                .font(AppPalette.bodyFont())
                                .foregroundStyle(palette.inkBody)
                        }
                        .padding(.vertical, 8)
                    } else {
                        if let error = appState.buildError {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 8) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(palette.semantic(.p0).fg)
                                    Text(error)
                                        .font(AppPalette.compactFont())
                                        .foregroundStyle(palette.semantic(.p0).fg)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                }
                                HStack(spacing: 8) {
                                    SecondaryActionButton(title: "重新选择词典文件夹", icon: "folder.badge.plus", compact: true) {
                                        appState.chooseDictionaryFolders()
                                    }
                                    if appState.selectedRelease != nil {
                                        SecondaryActionButton(title: "重试建立索引", icon: "arrow.clockwise", compact: true) {
                                            appState.rebuildCurrentIndex()
                                        }
                                    }
                                    Spacer()
                                }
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
                                Text(appState.isUsingSharedReadOnlyDictionary ? "已自动识别本机共享只读词典版本" : "已发现本地版本")
                                    .font(AppPalette.compactFont(weight: .medium))
                                    .foregroundStyle(palette.inkMuted)
                                ForEach(appState.releases, id: \.sourceSignature) { rel in
                                    Button {
                                        appState.selectRelease(rel)
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "books.vertical.fill")
                                                .foregroundStyle(palette.textAccent)
                                            Text("MedDRA \(rel.version)")
                                                .font(AppPalette.bodyFont(weight: .semibold))
                                                .foregroundStyle(palette.inkPrimary)
                                            SeverityBadge(
                                                severity: rel.isBilingual ? .ok : .p3,
                                                text: rel.languageDisplayLabel
                                            )
                                            Spacer()
                                            Text("载入")
                                                .font(AppPalette.compactFont(weight: .medium))
                                                .foregroundStyle(palette.textAccent)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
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

                        PrimaryActionButton(
                            title: "选择本地词典文件夹",
                            icon: "folder.badge.plus",
                            form: true
                        ) {
                            appState.chooseDictionaryFolders()
                        }
                        .padding(.top, 4)
                        .accessibilityIdentifier("welcome.chooseDictionary")

                        Text("不修改原始词典目录")
                            .font(AppPalette.microFont())
                            .foregroundStyle(palette.inkMuted)
                    }
                }
                .padding(.horizontal, 36)
                .padding(.vertical, 32)
                .frame(width: 500)
            }

            Spacer()
        }
        .padding(.bottom, AppPalette.outerPadding)
    }
}
