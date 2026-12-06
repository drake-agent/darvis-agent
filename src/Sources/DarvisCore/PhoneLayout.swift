import Foundation

public enum PhoneLayout: Equatable, Sendable {
    case split
    case single
    case deskFace

    public static func decide(regularWidth: Bool, regularHeight: Bool = true, width: Double, height: Double,
                              deskFacePref: Bool, deskDismissed: Bool) -> PhoneLayout {
        if regularWidth && regularHeight { return .split }
        if deskFacePref, width > height, !deskDismissed { return .deskFace }
        return .single
    }
}
