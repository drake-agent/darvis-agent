import Foundation

public enum LaunchMode {
    public static let isPlain = !CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
}
