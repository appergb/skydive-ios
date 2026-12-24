import ActivityKit
import Foundation

struct SkydiveAttributes: ActivityAttributes {
    static let replyURL = URL(string:"skydive://read-reply")!

    struct ContentState: Codable, Hashable {
        var phase: Phase = .ready
        var issue: ControlIssue?
        var hasUnreadUpdate = false
        var title: String { issue?.title ?? phase.title }
        var sharingActive: Bool { phase.sharingActive }
        var feedbackNote: SessionNote? {
            if case .feedback(let note) = phase { return note }
            return nil
        }
    }

    enum Phase: Codable, Hashable {
        case ready, sharing, paused, feedback(SessionNote)

        var title: String {
            switch self {
            case .ready: String(localized: "Connecting")
            case .sharing: String(localized: "Listening")
            case .paused: String(localized: "Sharing paused")
            case .feedback(let note):
                switch note.kind {
                case .reply: String(localized: "Reply")
                case .done: String(localized: "Done")
                case .progress: String(localized: "Working")
                case .help: String(localized: "Needs help")
                }
            }
        }

        var sharingActive: Bool {
            switch self {
            case .sharing, .feedback: true
            default: false
            }
        }
    }
}
