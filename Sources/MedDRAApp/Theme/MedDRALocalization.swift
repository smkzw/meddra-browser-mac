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
        ""
    }

    var labelZh: String {
        switch self {
        case .c0: return "完全匹配"
        case .c1: return "英美拼写与词形"
        case .c2: return "临床同义与缩写"
        case .c3: return "去除修饰语后匹配"
        case .c4: return "拼音与同音纠错"
        case .c5: return "部分词义匹配"
        case .c6: return "拼写与易混淆提示"
        case .c7: return "SMQ 与复合事件"
        }
    }

    var badgeZh: String {
        labelZh
    }
}

extension ClinicalWarningType {
    var labelZh: String {
        switch self {
        case .crossSOC: return "跨 SOC"
        case .compoundAE: return "复合事件"
        case .upcodingRisk: return "过度编码风险"
        case .ambiguous: return "同名术语归属不同"
        case .distinctPT: return "独立 PT"
        case .nonCurrentLLT: return "非现行 LLT"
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
        chineseShortName
    }

    var chineseShortName: String {
        switch self {
        case .ae: return "不良事件"
        case .mh: return "既往病史"
        case .cm: return "合并用药"
        case .ah: return "用药史"
        case .allergy: return "过敏史"
        case .ds: return "疾病史"
        case .sh: return "手术史"
        case .pr: return "操作"
        case .procedure: return "手术/操作"
        case .other: return "其他"
        }
    }

    var labelZh: String {
        switch self {
        case .ae: return "不良事件 (AE)"
        case .mh: return "既往病史 (MH)"
        case .cm: return "合并用药 (CM)"
        case .ah: return "用药史 (AH)"
        case .allergy: return "过敏史 (ALR)"
        case .ds: return "疾病史 (DS)"
        case .sh: return "手术史 (SH)"
        case .pr: return "操作 (PR)"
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
        case .and: return "同时包含（且）"
        case .or: return "任一满足（或）"
        case .not: return "排除（不含）"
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
        case "L1": return "临床同义词"
        case "L2": return "检验缩写"
        case "L3": return "核对警示"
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
        case .pending: return "需关注"
        case .accepted: return "已匹配"
        case .modified: return "已调整"
        case .rejected: return "已忽略"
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

enum MedDRASOCShortNames {
    private static let byCode: [UInt32: String] = [
        10005329: "血液淋巴",
        10007541: "心脏",
        10010331: "先天遗传",
        10013993: "耳及迷路",
        10014698: "内分泌",
        10015919: "眼器官",
        10017947: "胃肠",
        10018065: "全身反应",
        10019805: "肝胆",
        10021428: "免疫",
        10021881: "感染",
        10022117: "损伤中毒",
        10022891: "检查",
        10027433: "代谢营养",
        10028395: "肌肉骨骼",
        10029104: "肿瘤",
        10029205: "神经",
        10036585: "妊娠围产",
        10037175: "精神",
        10038359: "肾脏泌尿",
        10038604: "生殖乳腺",
        10038738: "呼吸",
        10040785: "皮肤皮下",
        10041244: "社会环境",
        10042613: "手术操作",
        10047065: "血管淋巴",
        10077536: "产品问题"
    ]

    private static let byAbbrev: [String: String] = [
        "Blood": "血液淋巴",
        "Card": "心脏",
        "Cong": "先天遗传",
        "Ear": "耳及迷路",
        "Endo": "内分泌",
        "Eye": "眼器官",
        "Gastr": "胃肠",
        "Genrl": "全身反应",
        "Hepat": "肝胆",
        "Immun": "免疫",
        "Infec": "感染",
        "Inj&P": "损伤中毒",
        "Inv": "检查",
        "Metab": "代谢营养",
        "Musc": "肌肉骨骼",
        "Neopl": "肿瘤",
        "Nerv": "神经",
        "Preg": "妊娠围产",
        "Psych": "精神",
        "Renal": "肾脏泌尿",
        "Repro": "生殖乳腺",
        "Resp": "呼吸",
        "Skin": "皮肤皮下",
        "SocCi": "社会环境",
        "Surg": "手术操作",
        "Vasc": "血管淋巴",
        "Prod": "产品问题"
    ]

    static func shortName(code: UInt32, abbrev: String = "", zh: String = "", en: String = "", language: TermLanguage) -> String {
        if language == .en {
            if !abbrev.isEmpty { return abbrev }
            return String(en.prefix(8))
        }
        if let mapped = byCode[code] { return mapped }
        if !abbrev.isEmpty, let mapped = byAbbrev[abbrev] { return mapped }
        return String((zh.isEmpty ? en : zh).prefix(4))
    }
}

extension PrimarySOC {
    var shortDisplayZh: String {
        MedDRASOCShortNames.shortName(code: code, abbrev: abbrev, zh: zh, en: en, language: .zh)
    }

    func shortDisplay(language: TermLanguage) -> String {
        MedDRASOCShortNames.shortName(code: code, abbrev: abbrev, zh: zh, en: en, language: language)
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

extension CodingStatus {
    var severity: SeverityLevel {
        switch self {
        case .matched: return .ok
        case .attention: return .p2
        case .adjusted: return .p3
        case .query: return .p1
        case .ignored: return .p3
        }
    }
}

extension CodingRisk {
    var severity: SeverityLevel {
        switch self {
        case .p0: return .p0
        case .p1: return .p1
        case .p2: return .p2
        case .ok: return .ok
        }
    }

    var shortClinicalLabelZh: String {
        switch self {
        case .p0: return "错码·非现行"
        case .p1: return "语义·漏拆"
        case .p2: return "歧义·提示"
        case .ok: return "核查一致"
        }
    }

    var labelZh: String {
        switch self {
        case .p0: return "严重异常（错码/非现行）"
        case .p1: return "重点复核（语义/漏拆）"
        case .p2: return "一般提示（歧义/仅PT）"
        case .ok: return "核查一致"
        }
    }
}

extension ConsistencyGroup.Kind {
    var labelZh: String {
        switch self {
        case .differentCodes: return "同词异码"
        case .differentTerms: return "同码异词"
        }
    }
}

extension ListingColumnRole {
    var labelZh: String {
        switch self {
        case .recommendedTerm: return "原话列"
        case .requiresExplicitSelection: return "待选列"
        case .existingCoding: return "已有编码"
        case .privateField: return "已跳过"
        case .metadata: return "附带列"
        case .other: return "常规列"
        }
    }

    var severity: SeverityLevel? {
        switch self {
        case .recommendedTerm: return .ok
        case .requiresExplicitSelection: return .p2
        case .existingCoding: return .p3
        case .privateField: return nil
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

// MARK: - v2.1 Incremental Cutoff Comparison Localization

extension CodingDiffCategory {
    var labelZh: String {
        switch self {
        case .unchangedInherited: return "未变更可沿用"
        case .added: return "本轮新增"
        case .modifiedVerbatim: return "原话/字段变更"
        case .dictionaryConflict: return "词典升级冲突"
        }
    }

    var compactBadgeZh: String {
        switch self {
        case .unchangedInherited: return "未变更"
        case .added: return "本轮新增"
        case .modifiedVerbatim: return "变更复核"
        case .dictionaryConflict: return "词典冲突"
        }
    }

    var severity: SeverityLevel {
        switch self {
        case .unchangedInherited: return .ok
        case .added: return .p3
        case .modifiedVerbatim: return .p2
        case .dictionaryConflict: return .p0
        }
    }

    var iconName: String {
        switch self {
        case .unchangedInherited: return "checkmark.shield"
        case .added: return "plus.circle.fill"
        case .modifiedVerbatim: return "exclamationmark.circle.fill"
        case .dictionaryConflict: return "exclamationmark.triangle.fill"
        }
    }
}

extension DiffMatchMode {
    var badgeZh: String {
        switch self {
        case .recordMatched: return "按受试者/记录对齐"
        case .termMatched: return "仅按术语对齐 · 缺受试者核验"
        }
    }

    var compactBadgeZh: String {
        switch self {
        case .recordMatched: return "按记录对齐"
        case .termMatched: return "仅按术语对齐"
        }
    }

    var severity: SeverityLevel {
        switch self {
        case .recordMatched: return .ok
        case .termMatched: return .p2
        }
    }

    var iconName: String {
        switch self {
        case .recordMatched: return "person.text.rectangle"
        case .termMatched: return "exclamationmark.circle.fill"
        }
    }

    var helpZh: String {
        switch self {
        case .recordMatched:
            return "上轮清单含受试者编号，已按受试者、编码类型及事件编号逐条核对"
        case .termMatched:
            return "上轮清单缺少受试者编号，仅按编码类型和原话比对，无法确认是否为同一条记录"
        }
    }
}

extension DictionaryConflictReason {
    var labelZh: String {
        switch self {
        case .missingLLT: return "上轮 LLT 在当前词典缺失"
        case .nonCurrentLLT: return "上轮 LLT 已变为非现行"
        case .parentPTChanged: return "父级 PT 已变更"
        }
    }

    func detailZh(
        previousLLT: UInt32?,
        previousPT: UInt32?,
        currentPT: UInt32?,
        previousLLTName: String? = nil,
        currentPTName: String? = nil
    ) -> String {
        let lltText = previousLLT.map { String($0) } ?? "—"
        switch self {
        case .missingLLT:
            return "上轮 LLT \(lltText) 在当前词典缺失，禁止自动沿用"
        case .nonCurrentLLT:
            if let name = previousLLTName, !name.isEmpty {
                return "上轮 LLT \(lltText)（\(name)）已变为非现行，禁止自动沿用"
            }
            return "上轮 LLT \(lltText) 已变为非现行，禁止自动沿用"
        case .parentPTChanged:
            if let prevPT = previousPT, let curPT = currentPT {
                let nameSuffix = currentPTName.flatMap { $0.isEmpty ? nil : "（\($0)）" } ?? ""
                return "父级 PT 变更：\(String(prevPT)) → \(String(curPT))\(nameSuffix)"
            }
            return "上轮 LLT 的父级 PT 已变更"
        }
    }
}

extension DiffFilter {
    var labelZh: String {
        switch self {
        case .all: return "全部"
        case .changesOnly: return "仅看变动与冲突"
        case .unchangedInherited: return "未变更可沿用"
        case .added: return "本轮新增"
        case .modifiedVerbatim: return "原话/字段变更"
        case .dictionaryConflict: return "词典升级冲突"
        }
    }
}

enum CodingDiffFieldLabels {
    static func labelZh(for key: String) -> String {
        switch key {
        case "VERBATIM": return "原始表述"
        case "START_DATE": return "开始日期"
        case "END_DATE": return "结束日期"
        case "SERIOUS": return "严重性(SAE)"
        case "SEVERITY": return "严重程度/分级"
        case "RELATIONSHIP": return "药物因果关系"
        case "PT_CODE": return "上轮 PT 待核验"
        case "LLT_CODE": return "上轮存在多码冲突"
        case "TERM_TYPE": return "编码类型变更"
        case "RECORD_ANCHOR": return "记录对齐不唯一"
        case "DECISION": return "上轮审阅状态不一致"
        case "NOTE": return "复合事件缺少有效改码依据"
        default: return "其他字段（\(key)）"
        }
    }
}

enum CodingSourceDisplay {
    static func label(_ row:CodingRowSummary) -> String {
        guard row.status == .attention else { return row.source }
        switch row.sourceKind {
        case .aiSuggestion: return "AI 建议"
        case .compound: return "请核实是否拆分"
        case .nonCurrent: return "非现行 LLT"
        case .conflict: return "编码不一致"
        case .unmatched: return "暂无候选"
        case .ambiguous: return "同名术语归属不同"
        default:
            if row.sameNameCount > row.samePTDuplicateCount { return "同名术语归属不同" }
            if row.reasonKind == .exact || row.reasonKind == .standard { return "需核对" }
            if row.source.contains("精确匹配") || row.source.contains("完全匹配") { return "需核对" }
            return row.source
        }
    }
}
