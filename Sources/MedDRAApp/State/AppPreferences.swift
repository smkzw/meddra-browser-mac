import Foundation
import MedDRACore
import SwiftUI

enum AppAppearance: String, CaseIterable, Codable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum TermLanguage: String, CaseIterable, Codable, Identifiable {
    case bilingual, zh, en
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .bilingual: return "双语"
        case .zh: return "中"
        case .en: return "英"
        }
    }
}

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case search, browse, coding
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .search: return "临床检索"
        case .browse: return "层级与 SMQ"
        case .coding: return "批量编码"
        }
    }
    var iconName: String {
        switch self {
        case .search: return "magnifyingglass"
        case .browse: return "list.bullet.indent"
        case .coding: return "tablecells.badge.ellipsis"
        }
    }
}

enum BrowseSubMode: String, CaseIterable, Identifiable {
    case tree, smq
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .tree: return "SOC 5 级树"
        case .smq: return "SMQ 列表"
        }
    }
}

enum SearchMode: String, CaseIterable, Identifiable {
    case clinical, advanced
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .clinical: return "临床智能检索"
        case .advanced: return "布尔高级搜索"
        }
    }
}

enum BinHistoryTab: String, CaseIterable, Identifiable {
    case bin, history
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .bin: return "收藏夹"
        case .history: return "操作历史"
        }
    }
}

enum CodingFilter: String, CaseIterable, Identifiable {
    case all, pending, accepted, modified, rejected, querySplit, warningsOrCompound
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .all: return "全部"
        case .pending: return "待人工确认"
        case .accepted: return "人工接受"
        case .modified: return "人工改码"
        case .rejected: return "人工拒绝"
        case .querySplit: return "待质疑/拆分"
        case .warningsOrCompound: return "含警示/复合"
        }
    }
}

enum InspectorSelection: Equatable {
    case term(MedDRATerm)
    case smq(UInt32)
}

/// Non-sensitive bookmarked dictionary term or SMQ code only. Zero subject data.
struct PinnedItem: Codable, Identifiable, Equatable {
    let id: String
    let code: UInt32
    let isSMQ: Bool
    let levelRaw: UInt32
    let zh: String
    let en: String
    let addedAt: Date

    var level: TermLevel? { isSMQ ? nil : TermLevel(rawValue: levelRaw) }
    var shortBadge: String { isSMQ ? "SMQ" : (level?.shortCode ?? "PT") }

    init(term: MedDRATerm) {
        self.id = "term:\(term.id)"
        self.code = term.code
        self.isSMQ = false
        self.levelRaw = term.level.rawValue
        self.zh = term.zh
        self.en = term.en
        self.addedAt = Date()
    }

    init(smq: SMQ) {
        self.id = "smq:\(smq.code)"
        self.code = smq.code
        self.isSMQ = true
        self.levelRaw = 99
        self.zh = smq.zh
        self.en = smq.en
        self.addedAt = Date()
    }

    func displayName(language: TermLanguage) -> String {
        switch language {
        case .bilingual:
            if !zh.isEmpty && !en.isEmpty { return "\(zh) / \(en)" }
            return zh.isEmpty ? en : zh
        case .zh:
            return zh.isEmpty ? en : zh
        case .en:
            return en.isEmpty ? zh : en
        }
    }
}

/// Non-sensitive dictionary navigation/search history only. Max 100 items.
struct HistoryItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case search, term, smq
        var labelZh: String {
            switch self {
            case .search: return "检索"
            case .term: return "术语"
            case .smq: return "SMQ"
            }
        }
    }

    let id: UUID
    let kind: Kind
    let title: String
    let subtitle: String
    let code: UInt32?
    let levelRaw: UInt32?
    let timestamp: Date

    init(kind: Kind, title: String, subtitle: String, code: UInt32? = nil, levelRaw: UInt32? = nil) {
        self.id = UUID()
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.code = code
        self.levelRaw = levelRaw
        self.timestamp = Date()
    }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let severity: SeverityLevel
}

struct StoredPreferences: Codable {
    var rootPaths: [String] = []
    var lastSelectedVersion: String?
    var appearance: AppAppearance = .system
    var language: TermLanguage = .bilingual
    var inspectorWidth: Double = 380
    var browseSidebarWidth: Double = 276
    var pinnedItems: [PinnedItem] = []
    var historyItems: [HistoryItem] = []
}

/// Stores ONLY non-sensitive UI preferences & dictionary bookmarks.
/// Never persists Data Listing data, subject records, or coding decisions.
final class PreferencesStore {
    private let key = "com.meddrabrowser.preferences.v1"
    private let ephemeral: Bool

    init(ephemeral: Bool = ProcessInfo.processInfo.environment["MEDDRA_EPHEMERAL_PREFS"] == "1") {
        self.ephemeral = ephemeral
    }

    func load() -> StoredPreferences {
        guard !ephemeral,
              let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(StoredPreferences.self, from: data) else {
            return StoredPreferences()
        }
        return decoded
    }

    func save(_ prefs: StoredPreferences) {
        guard !ephemeral else { return }
        if let encoded = try? JSONEncoder().encode(prefs) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
}
