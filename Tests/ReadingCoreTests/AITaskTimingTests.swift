import Foundation
import XCTest
@testable import ReadingCore

final class AITaskTimingTests: XCTestCase {
    func testLegacyTimingOrderDecodesAndSavesDeterministically() throws {
        let first = Data(#"{"stages":["waiting",1.5,"streamedReasoning",2.5,"preparation",0.5],"requestTime":["review",2,"primary",2]}"#.utf8)
        let second = Data(#"{"stages":["preparation",0.5,"streamedReasoning",2.5,"waiting",1.5],"requestTime":["primary",2,"review",2]}"#.utf8)
        let read = JSONDecoder()
        let report = try read.decode(AITaskTimingReport.self, from: first)
        let other = try read.decode(AITaskTimingReport.self, from: second)
        XCTAssertEqual(report, other)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let saved = try encoder.encode(report)
        XCTAssertEqual(saved, try encoder.encode(other))
        XCTAssertEqual(saved, try encoder.encode(read.decode(AITaskTimingReport.self, from: saved)))
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(String(decoding: saved, as: UTF8.self),
                       #"{"requestTime":["primary",2,"review",2],"stages":["preparation",0.5,"waiting",1.5,"streamedReasoning",2.5]}"#)
    }

    func testTaskWallTimeIncludesQueueAndSeparatesReviewAndCorrection() {
        var timing = AITaskTiming(startedAt: 100)
        timing.receive(.init(.waitingForSlot, monotonicTime: 105))
        timing.receive(.init(.waitingForResponse, requestPurpose: .primary, monotonicTime: 109))
        timing.receive(.init(.receiving, monotonicTime: 110))
        timing.receive(.init(.reasoning, monotonicTime: 120))
        timing.receive(.init(.reasoning, monotonicTime: 122))
        timing.receive(.init(.receivingTools, monotonicTime: 132))
        timing.receive(.init(.requestCompleted, monotonicTime: 134))
        timing.receive(.init(.performingTool, monotonicTime: 135))
        timing.receive(.init(.saving, monotonicTime: 137))
        timing.receive(.init(.toolCompleted, monotonicTime: 138))
        timing.markFirstWorkbenchReady(at: 139)
        timing.markFirstWorkbenchReady(at: 149)
        timing.receive(.init(.waitingForResponse, requestPurpose: .review, monotonicTime: 140))
        timing.receive(.init(.answering, monotonicTime: 145))
        timing.receive(.init(.requestCompleted, monotonicTime: 149))
        timing.receive(.init(.requestCompleted, citationCheckSeconds: 0.25, monotonicTime: 149.5))
        timing.receive(.init(.waitingForResponse, requestPurpose: .correction, monotonicTime: 150))
        timing.receive(.init(.answering, monotonicTime: 154))
        timing.receive(.init(.saving, monotonicTime: 156))
        timing.receive(.init(.presenting, monotonicTime: 159))
        timing.finish(at: 160)
        let report = timing.report(at: 900)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.total, 60)
        XCTAssertEqual(report.stages, [.preparation: 5, .queue: 4, .waiting: 20, .streamedReasoning: 12,
                                        .receivingOperations: 2, .receivingAnswer: 6, .checking: 4, .tools: 2, .saving: 4, .presentation: 1])
        XCTAssertEqual(report.requestTime, [.primary: 25, .review: 9, .correction: 6])
        XCTAssertEqual(report.transportSeconds, 40)
        XCTAssertEqual(report.localProcessingSeconds, 16)
        XCTAssertEqual(report.firstWorkbenchReadySeconds, 39)
        XCTAssertEqual(report.citationCheckSeconds, 0.25)
    }

    func testBufferedReasoningCountsDoNotPretendToMeasureThinkingTime() {
        var timing = AITaskTiming(startedAt: 0)
        timing.receive(.init(.waitingForResponse, monotonicTime: 1))
        timing.receive(.init(.answering, reasoningCharacters: 100, monotonicTime: 7))
        timing.receive(.init(.requestCompleted, monotonicTime: 8))
        timing.receive(.init(.awaitingReader, monotonicTime: 9))
        let report = timing.report(at: 14)
        XCTAssertEqual(report.total, 14)
        XCTAssertEqual(report.stages[.waiting], 6)
        XCTAssertEqual(report.stages[.awaitingReader], 5)
        XCTAssertNil(report.stages[.streamedReasoning])
        XCTAssertEqual(report.percent(7), 50)
    }

    func testRequestTimingMeasuresFirstFragmentAndKeepsCorrectionSeparate() throws {
        let first = UUID(), correction = UUID()
        var timing = AITaskTiming(startedAt: 0)
        timing.receive(.init(.waitingForSlot, monotonicTime: 1))
        timing.receive(.init(.waitingForResponse, requestID: first, requestPurpose: .review, monotonicTime: 3))
        timing.receive(.init(.receiving, requestID: first, receivedBytes: 1, monotonicTime: 4))
        timing.receive(.init(.reasoning, requestID: first, reasoningCharacters: 1, monotonicTime: 8))
        timing.receive(.init(.answering, requestID: first, answerCharacters: 1, monotonicTime: 18))
        timing.receive(.init(.requestCompleted, requestID: first, monotonicTime: 22))
        timing.receive(.init(.waitingForResponse, requestID: correction, requestPurpose: .correction, monotonicTime: 24))
        timing.receive(.init(.receivingTools, requestID: correction, monotonicTime: 27))
        timing.receive(.init(.requestCompleted, requestID: correction, monotonicTime: 29))
        timing.finish(at: 31)
        let review = try XCTUnwrap(timing.requestReport(first, at: 200))
        let repair = try XCTUnwrap(timing.requestReport(correction, at: 200))
        XCTAssertEqual(review.firstOutputSeconds, 5)
        XCTAssertEqual(review.reasoningSeconds, 10)
        XCTAssertEqual(review.transportSeconds, 19)
        XCTAssertEqual(repair.firstOutputSeconds, 3)
        XCTAssertNil(repair.reasoningSeconds)
        XCTAssertEqual(repair.transportSeconds, 5)
        XCTAssertEqual(timing.report(at: 200).requestTime, [.review: 19, .correction: 5])
        XCTAssertTrue(review.isValid && repair.isValid)
    }

    func testEmptyAndCombinedStreamFragmentsKeepRealPhaseBoundaries() throws {
        let decoder = ProviderStreamDecoder()
        var observed: [AIProgressPhase] = []
        decoder.onProgress = { if observed.last != $0.phase { observed.append($0.phase) } }
        let stream = """
        data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"","reasoning_content":""}}]}

        data: {"choices":[{"index":0,"delta":{"reasoning_content":"thought"}}]}

        data: {"choices":[{"index":0,"delta":{"content":"answer"},"finish_reason":"stop"}]}


        """
        try decoder.append(Data(stream.utf8))
        XCTAssertEqual(observed, [.reasoning, .answering])
        XCTAssertEqual(decoder.snapshot.answerCharacters, 6)
        let result = try decoder.finish()
        XCTAssertEqual(result.0.content, "answer")
    }
}
