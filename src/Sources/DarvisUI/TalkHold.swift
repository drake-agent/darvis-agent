import Foundation

@MainActor
enum TalkHold {
    case idle
    case armed
    case preparing(heard: String?)
    case listening(heard: String?)
    case finishing
    case attachingPictures(any PointingSession)

    var isPreparing: Bool { if case .preparing = self { true } else { false } }
    var isListening: Bool { if case .listening = self { true } else { false } }
    var isFinishing: Bool {
        switch self {
        case .finishing, .attachingPictures: true
        default: false
        }
    }
    var isPending: Bool { isPreparing || isFinishing }
    var isActive: Bool {
        switch self {
        case .idle, .armed: false
        default: true
        }
    }
    var heard: String? {
        switch self {
        case .preparing(let heard), .listening(let heard): heard
        default: nil
        }
    }
}
