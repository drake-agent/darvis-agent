import Foundation

public enum AgentWork {
    public static let enabledKey = "darvis.agentWork.enabled"

    public static let enabledSetting = Setting(enabledKey, default: false)
    public static var enabled: Bool { enabledSetting.value() }
}
