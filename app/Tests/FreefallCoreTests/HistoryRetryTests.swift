import Testing
@testable import FreefallCore

@Suite struct HistoryRetryTests {
    let local = LocalVision.providerName

    @Test func onlyFinishedRecordsCanRetry() {
        for state in ["active", "queued", "unknown"] {
            #expect(HistoryRetry(id: "1", title: "查找 搜索", state: state, provider: local) == nil)
        }
        #expect(HistoryRetry(id: "2", title: "  ", state: "stopped", provider: local) == nil)
    }

    @Test func retryUsesTheWordsNotTheLastClick() throws {
        for state in ["done", "stopped"] {
            for text in LocalVision.examples {
                let request = try #require(HistoryRetry(id: "4", title: text, state: state, provider: local))
                #expect(request.action == .preview)
                #expect(request.previewText(currentProvider: local) == text)
                #expect(request.previewText(currentProvider: "OpenAI") == nil)
            }
        }
    }

    @Test func unsupportedTaskNeedsAnExplicitValidEdit() throws {
        let original = "阅读文档，再填表格"
        let request = try #require(HistoryRetry(id: "7", title: original, state: "stopped", provider: local))
        #expect(request.action == .edit)
        #expect(request.previewText(currentProvider: local) == nil)
        #expect(request.previewText(edited: original, currentProvider: local) == nil)
        #expect(request.previewText(edited: "  ", currentProvider: local) == nil)
        #expect(request.previewText(edited: " 查找 报表 ", currentProvider: local) == "查找 报表")
        #expect(request.title == original)
    }

    @Test func reviewBeforeUsingAnotherProvider() throws {
        let request = try #require(HistoryRetry(id: "3", title: "查找 搜索", state: "done", provider: "OpenAI"))
        #expect(request.action == .review)
        #expect(request.previewText(currentProvider: "OpenAI") == nil)
        #expect(request.previewText(edited: request.title, currentProvider: "Gemini") == nil)
        #expect(request.previewText(edited: request.title, currentProvider: "OpenAI") == request.title)
    }
}
