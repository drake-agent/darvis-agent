import Foundation

public enum EstateLiterals {
    public static var eveHost: String { MachineRegistry.host(for: .memoryServer) }

    #if DARVIS_GUEST
    public static let workspaceFolder = ""
    #else
    public static let workspaceFolder = "Alex workspace"
    #endif

    public static var compiledForGuest: Bool {
        #if DARVIS_GUEST
        true
        #else
        false
        #endif
    }
}
