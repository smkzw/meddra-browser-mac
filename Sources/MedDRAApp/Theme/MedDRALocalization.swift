import Foundation
import MedDRACore

import SwiftUI

extension TermLevel {
    var shortCode: String {
        switch self {
        case .soc: return "SOC"
        case .hlgt: return "HLGT"
        case .hlt: return "HLT"
        case .pt: return "PT"
        case .llt: return "LLT"
        }
    }

    var labelZh: String {
        switch self {
        case .soc: return "系统器官分类"
        case .hlgt: return "高位组语"
        case .hlt: return "高位语"
        case .pt: return "首选语"
        case .llt: return "低位语"
        }
    }

    var shortWithZh: String {
        "\(shortCode) · \(labelZh)"
    }
}

extension MatchChannel {
    var shortCode: String {
        "C\(rawValue)"
    }

    var labelZh: String {
        switch self {
        case .c0: return "完全匹配"
        case .c1: return "英美拼写与词形"
        case .c2: return "临床同义与缩写"
        case .c3: return "去修饰核心命中"
        case .c4: return "拼音与同音纠错"
        case .c5: return "包含与原话覆盖"
        case .c6: return "拼写与易混淆提示"
        case .c7: return "SMQ 与复合事件"
        }
    }

    var badgeZh: String {
        "\(shortCode) \(labelZh)"
    }
}

extension ClinicalWarningType {
    var labelZh: String {
        switch self {
        case .crossSOC: return "跨 SOC 警示"
        case .compoundAE: return "复合不良事件"
        case .upcodingRisk: return "过度编码风险"
        case .ambiguous: return "语义歧义需核对"
        case .distinctPT: return "独立 PT 核对"
        case .nonCurrentLLT: return "非当前 LLT"
        }
    }

    var severity: SeverityLevel {
        switch self {
        case .compoundAE: return .p0
        case .nonCurrentLLT, .upcodingRisk: return .p1
        case .crossSOC, .ambiguous, .distinctPT: return .p2
        }
    }

    var iconName: String {
        switch self {
        case .compoundAE: return "exclamationmark.triangle.fill"
        case .nonCurrentLLT: return "nosign"
        case .upcodingRisk: return "arrow.up.circle.fill"
        case .crossSOC: return "arrow.triangle.branch"
        case .ambiguous: return "questionmark.circle.fill"
        case .distinctPT: return "square.split.2x1.fill"
        }
    }
}

extension CodingType {
    var shortBadge: String {
        switch self {
        case .ae: return "AE"
        case .mh: return "MH"
        case .cm: return "CM"
        case .ah: return "AH"
        case .alr: return "ALR"
        case .ds: return "DS"
        case .procedure: return "手术"
        case .other: return "其他"
        }
    }

    var labelZh: String {
        switch self {
        case .ae: return "不良事件 (AE)"
        case .mh: return "既往病史 (MH)"
        case .cm: return "合并用药 (CM)"
        case .ah: return "用药史 (AH)"
        case .alr: return "过敏史 (ALR)"
        case .ds: return "疾病史 (DS)"
        case .procedure: return "手术 / 操作"
        case .other: return "其他术语"
        }
    }
}

extension TextOperator {
    var labelZh: String {
        switch self {
        case .contains: return "包含"
        case .exact: return "精确匹配"
        case .begins: return "开头为"
        case .ends: return "结尾为"
        }
    }

    static var uiCases: [TextOperator] { [.contains, .exact, .begins, .ends] }
}

extension BooleanOperator {
    var labelZh: String {
        switch self {
        case .and: return "且 (AND)"
        case .or: return "或 (OR)"
        case .not: return "非 (NOT)"
        }
    }

    var shortZh: String {
        switch self {
        case .and: return "且"
        case .or: return "或"
        case .not: return "不含"
        }
    }

    static var uiCases: [BooleanOperator] { [.and, .or, .not] }
}

extension ClinicalRule {
    var tierLabelZh: String {
        switch tier {
        case "L1": return "L1 临床同义"
        case "L2": return "L2 检验缩写"
        case "L3": return "L3 核对警示"
        case "trend": return "检验趋势"
        default: return "扩展规则"
        }
    }

    var tierSeverity: SeverityLevel {
        switch tier {
        case "L1": return .ok
        case "L2": return .p3
        case "L3": return .p1
        case "trend": return .p2
        default: return .p3
        }
    }

    var warningTypeEnum: ClinicalWarningType? {
        warningType.flatMap(ClinicalWarningType.init(rawValue:))
    }
}

extension ReviewState {
    var severity: SeverityLevel {
        switch self {
        case .pending: return .p3
        case .accepted: return .ok
        case .modified: return .p3
        case .rejected: return .p1
        case .querySplit: return .p0
        }
    }

    var iconName: String {
        switch self {
        case .pending: return "clock"
        case .accepted: return "checkmark.circle.fill"
        case .modified: return "pencil.circle.fill"
        case .rejected: return "xmark.circle.fill"
        case .querySplit: return "exclamationmark.bubble.fill"
        }
    }

    var shortLabelZh: String {
        switch self {
        case .pending: return "待审"
        case .accepted: return "已接受"
        case .modified: return "已改码"
        case .rejected: return "已拒绝"
        case .querySplit: return "待质疑"
        }
    }
}

extension MedDRATerm {
    var codeText: String { String(code) }

    func displayPrimary(language: TermLanguage) -> String {
        switch language {
        case .bilingual, .zh:
            return zh.isEmpty ? en : zh
        case .en:
            return en.isEmpty ? zh : en
        }
    }

    func displaySecondary(language: TermLanguage) -> String? {
        switch language {
        case .bilingual:
            if !zh.isEmpty && !en.isEmpty { return en }
            return nil
        case .zh, .en:
            return nil
        }
    }

    func singleLineName(language: TermLanguage) -> String {
        if let sec = displaySecondary(language: language) {
            return "\(displayPrimary(language: language)) / \(sec)"
        }
        return displayPrimary(language: language)
    }
}

extension PrimarySOC {
    var shortDisplayZh: String {
        if !abbrev.isEmpty { return abbrev }
        return String(zh.prefix(6))
    }

    func fullTooltip(language: TermLanguage) -> String {
        let base = "\(code) · \(abbrev)"
        switch language {
        case .bilingual: return "\(base) — \(zh) / \(en)"
        case .zh: return "\(base) — \(zh.isEmpty ? en : zh)"
        case .en: return "\(base) — \(en.isEmpty ? zh : en)"
        }
    }
}

extension SMQ {
    var codeText: String { String(code) }
    var isActive: Bool { status == "A" }
    var statusLabelZh: String { isActive ? "活动" : "非活动" }
    var algorithmLabelZh: String {
        algorithm.uppercased() == "Y" ? "算法式" : "非算法式"
    }

    func displayPrimary(language: TermLanguage) -> String {
        switch language {
        case .bilingual, .zh:
            return zh.isEmpty ? en : zh
        case .en:
            return en.isEmpty ? zh : en
        }
    }

    func displaySecondary(language: TermLanguage) -> String? {
        switch language {
        case .bilingual:
            if !zh.isEmpty && !en.isEmpty { return en }
            return nil
        case .zh, .en:
            return nil
        }
    }
}

extension SMQMember {
    var levelLabelZh: String {
        switch termLevel {
        case 4: return "PT"
        case 5: return "LLT"
        case 0: return "子 SMQ"
        default: return "层级 \(termLevel)"
        }
    }

    var statusLabelZh: String {
        status == "A" ? "活动" : "非活动"
    }

    var categoryLabelZh: String {
        let clean = category.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "—" : clean
    }
}

extension SMQMatchSource {
    var labelZh: String {
        switch self {
        case .name: return "名称"
        case .code: return "代码"
        case .member: return "成员"
        case .description: return "描述"
        }
    }

    var severity: SeverityLevel {
        switch self {
        case .name: return .ok
        case .code: return .p3
        case .member: return .p2
        case .description: return .p3
        }
    }
}

extension ListingColumnRole {
    var labelZh: String {
        switch self {
        case .recommendedTerm: return "推荐待编码"
        case .requiresExplicitSelection: return "需手动确认"
        case .existingCoding: return "已有编码参考"
        case .privateField: return "隐私列已锁定"
        case .metadata: return "推荐溯源"
        case .other: return "常规列"
        }
    }

    var severity: SeverityLevel? {
        switch self {
        case .recommendedTerm: return .ok
        case .requiresExplicitSelection: return .p2
        case .existingCoding: return .p3
        case .privateField: return .p1
        case .metadata: return .p3
        case .other: return nil
        }
    }
}

extension HierarchyPath {
    func nodes() -> [MedDRATerm] {
        [soc, hlgt, hlt, pt] + (llt.map { [$0] } ?? [])
    }

    func formattedBreadcrumb(language: TermLanguage, includePrimaryTag: Bool = true) -> String {
        let prefix = includePrimaryTag ? (isPrimary ? "[主 SOC] " : "[次 SOC] ") : ""
        let parts = nodes().map { "\($0.level.shortCode) \($0.codeText) \($0.displayPrimary(language: language))" }
        return prefix + parts.joined(separator: " > ")
    }

    func chain(upTo level: TermLevel) -> [MedDRATerm] {
        var list: [MedDRATerm] = [soc]
        if level.rawValue >= TermLevel.hlgt.rawValue { list.append(hlgt) }
        if level.rawValue >= TermLevel.hlt.rawValue { list.append(hlt) }
        if level.rawValue >= TermLevel.pt.rawValue { list.append(pt) }
        if level == .llt, let llt { list.append(llt) }
        return list
    }

    var pathKey: String {
        nodes().map { "\($0.level.shortCode.lowercased()):\($0.code)" }.joined(separator: "/")
    }
}

enum ByteFormatterZh {
    static func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB]
        formatter.countStyle = .file
        return formatter.string(fromByteCount: bytes)
    }
}
