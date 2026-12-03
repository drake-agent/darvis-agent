import Foundation

public enum PhoneLayout: Equatable, Sendable {
    case split
    case single
    case deskFace

    public static func decide(regularWidth: Bool, width: Double, height: Double, deskFacePref: Bool,
                              deskDismissed: Bool) -> PhoneLayout {
        if regularWidth { return .split }
        if deskFacePref, width > height, !deskDismissed { return .deskFace }
        return .single
    }
}
