import Foundation

enum ReadingWorkspaceQuestion: Equatable {
    case automatic, keepOpen, locateInTimeline

    // Evaluate the current request, not the appearance of a component name in
    // a quotation or a reference to something the reader already selected.
    private static let quoted = try! NSRegularExpression(pattern: #"「[^」]*」|『[^』]*』|“[^”]*”|"[^"\n]*"|\x60[^\x60\n]*\x60"#)
    private static let reading = try! NSRegularExpression(pattern:
        #"(?i)解释|解读|概括|总结|分析|比较|对比|说说|讲讲|了解|为什么|哪[个些几条件段]|哪一步|什么(?:意思|顺序|依据|关系)|(?:怎样|怎么|如何).{0,18}(?:发生|回事|得出|理解|画|打开|使用|定位|看)|\b(?:explain|describe|summari[sz]e|compare|interpret|what|why|how)\b"#)
    private static let hold = try! NSRegularExpression(pattern:
        #"(?i)保持(?:现有|当前|原来|原有|原先)?(?:画面|选中|筛选|视图|工作台)|只(?:想|要)?(?:读|看|解释|解读|回答|说清)|(?:无需|不用|别|不要)替?我?(?:切换|跳转|操作|调整(?:界面|画面|视图))|\b(?:keep|leave)\b.{0,32}\b(?:open|unchanged|as is)\b"#)
    private static let action = try! NSRegularExpression(pattern:
        #"(?i)^(?:\s|请|帮我|给我|麻烦|能否|能不能|可以|先|直接|再次|我想要|我想|把|将)*(?:(?:在|用|按|给|把|将|从|向)[^。！？\n]{0,54}?)?(定位|跳到|跳转|切换|切到|打开|展开|收起|高亮|标出|点亮|选中|显示|展示|聚焦|取景|缩放|放大|缩小|筛选|组合|组装|生成|创建|新建|整理成|加(?:进|到|入|一|个)|接入|补(?:进|到|上|一下)|改(?:成|为|名|一下)|调整|放(?:进|到)|移(?:到|动)|做(?:成|一|个|张)|保存|写入|记到|排成|一?[个张份](?:时间轴|地图|工作台|对照表|关系图|清单)|(?:please\s+|(?:can|could|would) you\s+|then\s+|also\s+)*(?:locate|show|open|expand|collapse|highlight|select|focus|zoom|filter|switch|add|create|build|save|move|rearrange)\b)"#)
    private static let nonDirective = try! NSRegularExpression(pattern:
        #"(?i)无需|不用|不必|不要|别替|如何|怎么|怎样|为什么|是否|哪[个些几条件段]|能看到|\b(?:not|without|how|why|whether)\b"#)
    private static let navigation = try! NSRegularExpression(pattern:
        #"(?i)定位|跳到|跳转|高亮|标出|点亮|选中|显示|展示|聚焦|\b(?:locate|show|highlight|select|focus)\b"#)
    private static let layoutChange = try! NSRegularExpression(pattern:
        #"(?i)^(?:组合|组装|生成|创建|新建|整理成|加|接入|补|改|调整|放|移|做|排成|(?:add|create|build|move|rearrange)\b)"#)

    private static func unquoted(_ question: String) -> String {
        let simplified = question.applyingTransform(.init("Traditional-Simplified"), reverse: false) ?? question
        return quoted.stringByReplacingMatches(in: simplified, range: span(simplified), withTemplate: "其内容")
    }

    private static func directives(in text: String) -> [(request: String, verb: String)] {
        let sentences = text.components(separatedBy: CharacterSet(charactersIn: "。！？；!\n?;"))
        return sentences.flatMap { sentence in
            let clauses = sentence.replacingOccurrences(of: #"(?i)(?:然后|顺便|同时|[并再](?!次)|,\s*and\s+|\band then\b)"#,
                with: "，", options: .regularExpression).components(separatedBy: CharacterSet(charactersIn: "，,"))
            return clauses.compactMap { clause -> (request: String, verb: String)? in
                guard let match = action.firstMatch(in: clause, range: span(clause)),
                      let verb = Range(match.range(at: 1), in: clause) else { return nil }
                let lead = String(clause[..<verb.lowerBound])
                guard nonDirective.firstMatch(in: lead, range: span(lead)) == nil else { return nil }
                return (clause.lowercased(), String(clause[verb]))
            }
        }
    }

    static func requestsLayoutChange(_ question: String) -> Bool {
        directives(in: unquoted(question)).contains { item in
            layoutChange.firstMatch(in: item.verb, range: span(item.verb)) != nil
        }
    }

    static func interpret(_ question: String, isInWorkspace: Bool) -> Self {
        let text = unquoted(question)
        let actions = directives(in: text)
        if !actions.isEmpty {
            let seeksMap = actions.contains { $0.request.contains("地图") || $0.request.contains("map") }
            let seeksTimeline = actions.contains { item in
                navigation.firstMatch(in: item.verb, range: span(item.verb)) != nil
                    && (item.request.contains("时间轴") || item.request.contains("timeline"))
            }
            return seeksTimeline && !seeksMap ? .locateInTimeline : .automatic
        }
        if hold.firstMatch(in: text, range: span(text)) != nil
            || isInWorkspace && reading.firstMatch(in: text, range: span(text)) != nil { return .keepOpen }
        return .automatic
    }

    private static func span(_ text: String) -> NSRange { NSRange(text.startIndex..., in: text) }
}
