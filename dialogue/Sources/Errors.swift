import Foundation

enum MindFailure: LocalizedError, Equatable {
    case timeout, interrupted
    case message(String)

    var errorDescription: String? {
        switch self {
        case .timeout: return "模型响应超时，未继续操作。"
        case .interrupted: return "已停止。"
        case .message(let t): return t
        }
    }
}
