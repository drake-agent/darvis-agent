import Foundation
import DarvisCore

public enum ResearchVerifier {
    public static func verify(_ draft: ResearchDraft, isFollowUp: Bool = false,
                              read: @Sendable (URL) async throws -> WebPageContent = { try await PublicPageReader.read($0, publicNetworkOnly: true) }) async throws -> ResearchResult {
        var sources: [ResearchSource] = []
        var seenURLs = Set<URL>()
        for candidate in draft.candidates {
            try Task.checkCancellation()
            do {
                let page = try await read(candidate.sourceURL)
                try Task.checkCancellation()
                guard page.sourceURL.scheme == "https", seenURLs.insert(page.sourceURL).inserted else {
                    throw DarvisError.unsupported("출처 주소 중복 또는 공개 주소 아님")
                }
                _ = try WebReadCommand.validatedURL(page.sourceURL.absoluteString)
                let normalized = normalize(page.text)
                guard candidate.points.allSatisfy({ normalized.contains(normalize($0.quote)) }) else {
                    throw DarvisError.unsupported("출처에 근거 문구 없음 · 이 후보 비교 숨김")
                }
                sources.append(.init(name: candidate.name, sourceURL: candidate.sourceURL, points: candidate.points, page: page))
            } catch {
                try Task.checkCancellation()
                let issue = (error as? DarvisError)?.localizedDescription ?? "출처 페이지를 읽지 못했어요. 원문을 열어 확인하거나 다른 후보로 다시 요청해 주세요."
                sources.append(.init(name: candidate.name, sourceURL: candidate.sourceURL, points: [], issue: issue))
            }
        }
        var result = ResearchResult(summary: nil, candidates: sources, caveats: draft.caveats, isFollowUp: isFollowUp ? true : nil)
        if result.isComplete { result.summary = draft.summary }
        return result
    }
    private static func normalize(_ text: String) -> String { text.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}
