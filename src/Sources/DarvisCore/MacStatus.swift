import Foundation

public struct MacStatus: Codable, Sendable, Equatable {
    public var cpuPercent: Double
    public var ramUsedBytes: UInt64
    public var ramTotalBytes: UInt64

    public init(cpuPercent: Double, ramUsedBytes: UInt64, ramTotalBytes: UInt64) {
        self.cpuPercent = cpuPercent; self.ramUsedBytes = ramUsedBytes; self.ramTotalBytes = ramTotalBytes
    }

    public var isValid: Bool {
        cpuPercent.isFinite && (0...100).contains(cpuPercent) && ramTotalBytes > 0 && ramUsedBytes <= ramTotalBytes
    }
}

public protocol MacStatusSource: Sendable {
    func macStatus() async throws -> MacStatus?
}
