#if INTERNAL_DGX
import Foundation

public struct Candidate: Sendable {
    public let code: UInt32, name, pt: String
}
public struct JudgeItem: Sendable {
    public let id, term: String, domain: CodingType, candidates: [Candidate]
}
public enum Advice: Sendable { case accept, review, abstain }
public struct Judgement: Sendable {
    public let id: String, scores: [UInt32:Double], confidence, margin: Double, advice: Advice
    let split: Double?
    public init(id:String, scores:[UInt32:Double], confidence:Double, margin:Double, advice:Advice, split:Double? = nil) {
        self.split = split
        self.id = id
        self.scores = scores
        self.confidence = confidence
        self.margin = margin
        self.advice = advice
    }
}
public protocol Stage1CandidateJudge: Sendable {
    func judge(_ items:[JudgeItem]) async throws -> [Judgement]
}

public struct TwoStageCodingOrchestrator: Sendable {
    public struct Calibration: Sendable {
        public let dictionary: DictionaryIdentity, confidence, margin: Double
        public init(dictionary:DictionaryIdentity, confidence:Double, margin:Double) {
            self.dictionary = dictionary
            self.confidence = confidence
            self.margin = margin
        }
    }
    public static var externalDistribution: Bool {
        #if MEDDRA_EXTERNAL
        return true
        #else
        return Bundle.main.object(forInfoDictionaryKey: "MedDRAExternalDistribution") as? Bool == true
        #endif
    }

    public static func fastTriage(stage2: LLMClient, endpointID: EndpointID, credential: Credential,
                                 enabled: Bool, external: Bool = false) -> Self? {
        guard EndpointID.dgx.url() != nil, enabled, !external, !externalDistribution, stage2.enabled, endpointID != .custom,
              endpointID.url() == stage2.preset.baseURL, credential.available else { return nil }
        return Self(stage2: stage2, endpointID: endpointID, stage1: Clef2Stage1Judge(key: credential.key),
                    internalOptIn: true, timeout: .seconds(80))
    }

    var usesClef: Bool { stage1 is Clef2Stage1Judge }
    var hasJudge: Bool { stage1 != nil }
    public let stage2: LLMClient
    private let stage1: (any Stage1CandidateJudge)?, calibration: Calibration?, timeout: Duration

    public init(stage2:LLMClient, endpointID:EndpointID, stage1:(any Stage1CandidateJudge)? = nil, calibration:Calibration? = nil,
                internalOptIn:Bool = false, timeout:Duration = .seconds(2)) {
        self.stage2 = stage2
        let endpoint = stage2.preset.baseURL
        self.stage1 = !Self.externalDistribution && internalOptIn && stage2.enabled &&
            endpointID != .custom && endpointID.url() == endpoint ? stage1 : nil
        self.calibration = calibration
        self.timeout = timeout
    }

    func select(_ items:[JudgeItem], dictionary:DictionaryIdentity) async throws -> [String:UInt32] {
        try await selectPacket(items, dictionary: dictionary)?.accepted.mapValues(\.code) ?? [:]
    }

    struct Choice: Sendable {
        let code: UInt32
        let confidence: Double
        var margin: Double? = nil
        var split: Double? = nil
    }

    struct Selection: Sendable {
        var accepted = [String:Choice]()
        var reconsider = Set<String>()
    }

    // nil signals an unavailable judge. Stop probing it for the rest of this batch.
    func selectPacket(_ items: [JudgeItem], dictionary: DictionaryIdentity) async throws -> Selection? {
        try Task.checkCancellation()
        guard let stage1, !items.isEmpty else { return nil }
        if !usesClef {
            guard let calibration, calibration.dictionary == dictionary,
                  calibration.confidence > 0, calibration.confidence <= 1,
                  calibration.margin > 0, calibration.margin <= 1 else { return nil }
        }
        // A transport which ignores cancellation must not hold up the fallback.
        let (stream, continuation) = AsyncStream<[Judgement]>.makeStream()
        let call = Task {
            let values = (try? await stage1.judge(items)) ?? []
            continuation.yield(values)
        }
        let timer = Task {
            try await Task.sleep(for:timeout)
            continuation.finish()
        }
        defer { call.cancel(); timer.cancel(); continuation.finish() }
        var iterator = stream.makeAsyncIterator()
        let answers = await iterator.next() ?? []
        try Task.checkCancellation()
        guard !answers.isEmpty else { return nil }
        if usesClef {
            guard items.count == answers.count else { return nil }
            var result = Selection()
            for (item, answer) in zip(items, answers) {
                guard item.id == answer.id, let split = answer.split else { return nil }
                if item.candidates.count == 1 && answer.confidence < 0.90 && split <= 0.10 {
                    result.reconsider.insert(item.id)
                }
                guard answer.advice == .accept else { continue }
                guard let selected = answer.scores.first(where: { $0.value == answer.confidence }),
                      item.candidates.prefix(5).contains(where: { $0.code == selected.key }) else { return nil }
                result.accepted[item.id] = Choice(code:selected.key, confidence:answer.confidence,
                                           margin:item.candidates.count > 1 ? answer.margin : nil, split:answer.split)
            }
            return result
        }
        guard let calibration else { return nil }
        let grouped = Dictionary(grouping:answers,by:\.id)
        var accepted = [String:Choice]()
        for item in items {
            guard let group = grouped[item.id], group.count == 1, let answer = group.first,
                  answer.advice == .accept, answer.scores.count >= 2,
                  Set(answer.scores.keys) == Set(item.candidates.map(\.code)),
                  answer.scores.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { continue }
            let sorted = answer.scores.sorted { $0.value > $1.value }
            let score = sorted[0].value, gap = score - sorted[1].value
            guard score >= calibration.confidence, gap >= calibration.margin,
                  abs(answer.confidence-score) < 1e-9, abs(answer.margin-gap) < 1e-9 else { continue }
            accepted[item.id] = Choice(code:sorted[0].key, confidence:score)
        }
        return Selection(accepted:accepted)
    }
}

public typealias CodingPipeline = TwoStageCodingOrchestrator
#else
/// No optional preprocessing service exists in public builds.
public enum CodingPipeline {}
#endif
