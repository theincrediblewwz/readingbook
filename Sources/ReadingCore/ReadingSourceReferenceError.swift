import Foundation

/// A failed wire shape is returned to the model, not silently stripped of
/// contradictory fields. Only text provided within this task may be reused.
struct ReadingSourceReferenceError: LocalizedError {
    struct Issue: Codable, Sendable {
        let path: String
        let sourceRef: String
        let reason: String
        let removeFields: [String]
        let sourceRefIsValid: Bool
        let correctedShapeExample: [String: String]?
    }
    let issueValues: [Issue]
    let affectedCount: Int
    var issues: [[String: Any]] {
        guard let data = try? JSONEncoder().encode(issueValues),
              let values = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return values
    }
    var errorDescription: String? { "原文引用格式未通过核验；请按sourceReferenceIssues修正全部\(affectedCount)处后重交。整批未保存。" }
    static let repairRule = "采用sourceRef时只保留它及锚点自己的clientID。证据可共用同批唯一声明的锚点，原句须已提供。出错路径指向声明时，沿用原clientID并修正这一处，其他证据可继续引用它。手写引文用真实unitID与逐字quote。"
}
