import Foundation
import XCTest
@testable import ReadingCore

final class ProviderThinkingPolicyTests: XCTestCase {
    private func body(_ url: String, _ model: String, messages: [[String: Any]] = [["role": "user", "content": "核对"]],
                      tools: [[String: Any]] = [], stream: Bool = false, finalOnly: Bool = false) throws -> [String: Any] {
        let prepared = try ProviderClient.prepare(messages: messages, tools: tools,
            settings: .init(baseURL: url, model: model, maxOutputTokens: 512), apiKey: "", remainingTokens: 8000,
            stream: stream, finalOnly: finalOnly)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(prepared.request.httpBody)) as? [String: Any])
    }
    func testOfficialDeepSeekUsesDocumentedMaximumForOrdinaryAndReviewRequests() throws {
        for model in ["deepseek-flash", "deepseek-v4-pro"] {
            let plain = try body("https://api.deepseek.com", model)
            XCTAssertEqual(plain["reasoning_effort"] as? String, "max")
            XCTAssertEqual(plain["max_tokens"] as? Int, 512, "思考强度和用户的输出上限是两个参数，不暗中改写上限")
            let streamed = try body("https://api.deepseek.com/v1", model, stream: true)
            XCTAssertEqual(streamed["reasoning_effort"] as? String, "max")
            XCTAssertNil(streamed["tools"])
        }
    }
    func testMaximumThinkingKeepsMidConversationToolDiscoveryAndCompositionAvailable() throws {
        let tool: [String: Any] = ["type": "function", "function": ["name": "component_show", "parameters": ["type": "object"]]]
        let value = try body("https://api.deepseek.com", "deepseek-flash", tools: [tool], stream: true)
        XCTAssertEqual(value["reasoning_effort"] as? String, "max")
        XCTAssertEqual(value["tool_choice"] as? String, "auto")
        XCTAssertEqual((value["tools"] as? [[String: Any]])?.count, 1)
    }
    func testProviderSpecificThinkingParameterDoesNotEscapeToOtherServicesOrUnknownModels() throws {
        for (url, model) in [("https://api.deepseek.com", "legacy-custom"), ("https://proxy.example", "deepseek-flash"),
                             ("https://api.deepseek.com.example", "deepseek-flash"), ("http://127.0.0.1:11434", "offline")] {
            XCTAssertNil(try body(url, model)["reasoning_effort"])
        }
    }

    func testOfficialMiMoEnablesDeepThinkingAndKeepsToolConversation() throws {
        let url = "https://api.xiaomimimo.com/v1", model = "mimo-v2.6-flash"
        let call: [String: Any] = ["id": "call-1", "type": "function", "function": ["name": "components_list", "arguments": "{}"]]
        let tool: [String: Any] = ["type": "function", "function": ["name": "components_list"]]
        let messages: [[String: Any]] = [
            ["role": "user", "content": "查看工作台"],
            ["role": "assistant", "content": NSNull(), "reasoning_content": "本轮已返回的思考", "tool_calls": [call]],
            ["role": "tool", "tool_call_id": "call-1", "content": "工作台名单"]
        ]
        let followup = try body(url, model, messages: messages, tools: [tool], stream: true)
        let sent = try XCTUnwrap(followup["messages"] as? [[String: Any]])
        XCTAssertEqual(sent[1]["reasoning_content"] as? String, "本轮已返回的思考")
        XCTAssertEqual(followup["tool_choice"] as? String, "auto")
        let final = try body(url, model, messages: messages, tools: [tool], finalOnly: true)
        XCTAssertNil(final["tools"]); XCTAssertNil(final["tool_choice"])
        for request in [followup, final, try body(url, model)] {
            XCTAssertEqual(request["thinking"] as? [String: String], ["type": "enabled"])
            XCTAssertEqual(request["max_completion_tokens"] as? Int, 512)
            XCTAssertNil(request["max_tokens"]); XCTAssertNil(request["reasoning_effort"])
        }

        let other = try body("https://proxy.example", model, tools: [tool], finalOnly: true)
        XCTAssertNil(other["thinking"])
        XCTAssertEqual(other["max_tokens"] as? Int, 512)
        XCTAssertEqual(other["tool_choice"] as? String, "none")
        XCTAssertNotNil(other["tools"])
    }
    func testLocalCorrectionReplaysAnEmptyReasoningFieldOnlyInTheActiveDeepSeekToolTurn() throws {
        let messages: [[String: Any]] = [
            ["role": "user", "content": "前一次问题"],
            ["role": "assistant", "content": "前一次存档"],
            ["role": "user", "content": "现在打开原文面板"],
            ["role": "assistant", "content": "阶段结果", "reasoning_content": "已经返回的思考内容"],
            ["role": "assistant", "content": "待纠正草稿"],
            ReadingQueryFeedback.correctionMessage("只确认面板状态。")
        ]
        let tools: [[String: Any]] = [["type": "function", "function": ["name": "panel_present"]]]
        let request = try body("https://api.deepseek.com", "deepseek-flash", messages: messages, tools: tools)
        let sent = try XCTUnwrap(request["messages"] as? [[String: Any]])
        XCTAssertNil(sent[1]["reasoning_content"])
        XCTAssertEqual(sent[3]["reasoning_content"] as? String, "已经返回的思考内容")
        XCTAssertEqual(sent[4]["reasoning_content"] as? String, "")
        for request in [try body("https://proxy.example", "deepseek-flash", messages: messages, tools: tools),
                        try body("https://api.deepseek.com", "deepseek-flash", messages: messages)] {
            XCTAssertNil((request["messages"] as? [[String: Any]])?[4]["reasoning_content"])
        }
    }
}
