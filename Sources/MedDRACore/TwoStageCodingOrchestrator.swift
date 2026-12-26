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
    public init(id:String, scores:[UInt32:Double], confidence:Double, margin:Double, advice:Advice) {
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
    public let stage2: LLMClient
    private let stage1: (any Stage1CandidateJudge)?, calibration: Calibration?, timeout: Duration

    public init(stage2:LLMClient, endpointID:EndpointID, stage1:(any Stage1CandidateJudge)? = nil, calibration:Calibration? = nil,
                internalOptIn:Bool = false, timeout:Duration = .seconds(2)) {
        self.stage2 = stage2
        let endpoint = stage2.preset.baseURL
        self.stage1 = internalOptIn && stage2.enabled &&
            endpointID != .custom && endpointID.url() == endpoint ? stage1 : nil
        self.calibration = calibration
        self.timeout = timeout
    }

    func select(_ items:[JudgeItem], dictionary:DictionaryIdentity) async throws -> [String:UInt32] {
        try Task.checkCancellation()
        guard let stage1, let calibration, calibration.dictionary == dictionary,
              calibration.confidence > 0, calibration.confidence <= 1,
              calibration.margin > 0, calibration.margin <= 1, !items.isEmpty else { return [:] }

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
        let grouped = Dictionary(grouping:answers,by:\.id)
        var accepted = [String:UInt32]()
        for item in items {
            guard let group = grouped[item.id], group.count == 1, let answer = group.first,
                  answer.advice == .accept, answer.scores.count >= 2,
                  Set(answer.scores.keys) == Set(item.candidates.map(\.code)),
                  answer.scores.values.allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { continue }
            let sorted = answer.scores.sorted { $0.value > $1.value }
            let score = sorted[0].value, gap = score - sorted[1].value
            guard score >= calibration.confidence, gap >= calibration.margin,
                  abs(answer.confidence-score) < 1e-9, abs(answer.margin-gap) < 1e-9 else { continue }
            accepted[item.id] = sorted[0].key
        }
        return accepted
    }
}
