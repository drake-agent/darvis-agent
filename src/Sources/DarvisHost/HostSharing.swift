import Foundation
import Observation
import Darwin
#if os(macOS)
import IOKit
#endif
import DarvisCore

package enum HostShareCommit {
    package static func run(listen: () async throws -> Void, save: () throws -> Void, rollback: () async -> Void) async throws {
        try await listen()
        do { try save() }
        catch { await rollback(); throw error }
    }
}

package enum HostPairingChoice {
    package struct NeedsUser: LocalizedError {
        package init() {}
        package var errorDescription: String? { "휴대폰 연결을 다시 켜거나 새 코드를 발급해 주세요." }
    }

    package static func pick(rotate: Bool, reuseOnly: Bool = false, address: String, load: () throws -> PairingEndpoint?,
                             generate: () throws -> PairingEndpoint) throws -> (pair: PairingEndpoint, saved: PairingEndpoint?) {
        let saved = try rotate ? nil : load()
        if let saved, saved.host == address { return (saved, saved) }
        if reuseOnly { throw NeedsUser() }
        return (try generate(), saved)
    }

    package static func store(_ pair: PairingEndpoint, over saved: PairingEndpoint?,
                              write: (PairingEndpoint) throws -> Void = { try PairingKeychain.save($0, account: "host") }) throws {
        if pair != saved { try write(pair) }
    }
}

@MainActor @Observable public final class HostSharing {
    public var address = ""
    public var isRunning: Bool { endpoint != nil }
    public private(set) var isBusy = false
    public private(set) var endpoint: PairingEndpoint?
    public var error: String?
    public private(set) var pairedAddress: String?
    @ObservationIgnored private let listener = PairedListener()
    @ObservationIgnored private var healthTask: Task<Void, Never>?
    @ObservationIgnored private var activityWatch: Task<Void, Never>?

    public static let enabledKey = "darvis.sharing.enabled"
    public static var wasEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    public init(restorePairing: Bool = true) {
        let available = Self.addresses()
        let saved = restorePairing && LaunchMode.isPlain ? (try? PairingKeychain.load(account: "host"))?.host : nil
        pairedAddress = saved
        if let saved, available.contains(saved) { address = saved }
        else { address = available.first ?? "" }
    }

    public func start(client: HostClient, rotate: Bool = false, automatic: Bool = false) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        error = nil
        healthTask?.cancel()
        activityWatch?.cancel(); activityWatch = nil
        await listener.stop()
        endpoint = nil
        TaskActivityPush.shared.pairingStopped()
        do {
            let name = String((Host.current().localizedName ?? "Mac").prefix(24))
            let host = address
            let (pair, saved) = try HostPairingChoice.pick(rotate: rotate && !automatic, reuseOnly: automatic, address: host) {
                try PairingKeychain.load(account: "host")
            } generate: {
                try .generate(host: host, port: 18741, name: name)
            }
            let sharingListener = listener
            let bind = address
            try await HostShareCommit.run {
                try await sharingListener.start(endpoint: pair, bindHost: bind) { bytes in
                    try await HostRPC.handle(bytes, client: client)
                }
            } save: {
                try HostPairingChoice.store(pair, over: saved)
            } rollback: {
                await sharingListener.stop()
            }
            pairedAddress = pair.host
            Self.sharedHost = pair.host
            endpoint = pair
            AgentPush.shared.pairingStarted(pair, fresh: pair != saved)
            TaskActivityPush.shared.pairingStarted(pair, fresh: pair != saved)
            activityWatch = TaskActivityPush.shared.watch { try await client.listTasks() }
            UserDefaults.standard.set(true, forKey: Self.enabledKey)
            healthTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    guard let self else { return }
                    let live = await self.listener.isListening()
                    guard !Task.isCancelled else { return }
                    if !live {
                        await self.listener.stop()
                        self.activityWatch?.cancel(); self.activityWatch = nil
                        TaskActivityPush.shared.pairingStopped()
                        self.endpoint = nil
                        self.error = "연결 수신이 중단됐어요. 네트워크를 확인한 뒤 다시 켜 주세요."
                        return
                    }
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    public func stop() async {
        guard !isBusy else { return }
        isBusy = true
        healthTask?.cancel(); healthTask = nil
        await listener.stop()
        endpoint = nil
        AgentPush.shared.pairingStopped()
        activityWatch?.cancel(); activityWatch = nil
        TaskActivityPush.shared.pairingStopped()
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        isBusy = false
    }

    public nonisolated static func label(for address: String) -> String {
        if let tunnel = interfaces().first(where: { $0.0 == address && Tailnet.isTailscale($0.0, interface: $0.1) }) {
            return label(for: address, interface: tunnel.1)
        }
        return "같은 Wi-Fi · \(address)"
    }

    package nonisolated static func label(for address: String, interface: String) -> String {
        Tailnet.isTailscale(address, interface: interface) ? "Tailscale · \(address)" : "같은 Wi-Fi · \(address)"
    }

    public nonisolated static func addresses() -> [String] {
        ranked(interfaces().filter { host, _ in
            (try? PairingEndpoint(host: host, port: 18741, name: "Mac", identity: UUID(), secret: Data(repeating: 0, count: 32))) != nil
        })
    }

    private nonisolated static let sharedLock = NSLock()
    nonisolated(unsafe) private static var sharedHostValue: String?
    package nonisolated static var sharedHost: String? {
        get { sharedLock.withLock { sharedHostValue } }
        set { sharedLock.withLock { sharedHostValue = newValue } }
    }

    public nonisolated static func wakeMAC(for host: String? = nil) -> String? {
        let pairs = interfaces().filter { !Tailnet.isTailscale($0.0, interface: $0.1) }
        let paired = host ?? sharedHost
        let candidates = (pairs.filter { $0.0 == paired } + pairs.filter { $0.0 != paired }).map { $0.1 }
        let links = linkAddresses()
        for name in candidates {
            if let bytes = hardwareAddress(name) ?? links[name], bytes.count == 6, bytes.contains(where: { $0 != 0 }),
               bytes != maskedAddress {
                return bytes.map { String(format: "%02x", $0) }.joined(separator: ":") // pattern-ok:
            }
        }
        return nil
    }

    private nonisolated static let maskedAddress: [UInt8] = [0x02, 0, 0, 0, 0, 0]

    private nonisolated static func hardwareAddress(_ name: String) -> [UInt8]? {
        #if os(macOS)
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, name))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        let options = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        guard let data = IORegistryEntrySearchCFProperty(service, kIOServicePlane, "IOMACAddress" as CFString, kCFAllocatorDefault, options) as? Data,
              data.count == 6 else { return nil }
        return [UInt8](data)
        #else
        return nil
        #endif
    }

    private nonisolated static func linkAddresses() -> [String: [UInt8]] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [:] }
        defer { freeifaddrs(list) }
        var result: [String: [UInt8]] = [:]
        var cursor = list
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_LINK) else { continue }
            let bytes = address.withMemoryRebound(to: sockaddr_dl.self, capacity: 1) { link -> [UInt8] in
                let length = Int(link.pointee.sdl_alen)
                guard length > 0 else { return [] }
                let start = (MemoryLayout<sockaddr_dl>.offset(of: \sockaddr_dl.sdl_data) ?? 8) + Int(link.pointee.sdl_nlen)
                guard start + length <= Int(link.pointee.sdl_len) else { return [] }
                let raw = UnsafeRawPointer(link)
                return (0..<length).map { raw.load(fromByteOffset: start + $0, as: UInt8.self) }
            }
            result[String(cString: current.pointee.ifa_name)] = bytes
        }
        return result
    }

    package nonisolated static func ranked(_ pairs: [(String, String)]) -> [String] {
        var best: [String: String] = [:]
        for (host, interface) in pairs {
            if let existing = best[host], Tailnet.isTailscale(host, interface: existing) { continue }
            best[host] = interface
        }
        return best.keys.sorted { a, b in
            let at = Tailnet.isTailscale(a, interface: best[a] ?? "")
            let bt = Tailnet.isTailscale(b, interface: best[b] ?? "")
            if at != bt { return at }
            return a < b
        }
    }

    private nonisolated static func interfaces() -> [(String, String)] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var result: [(String, String)] = []
        var cursor = list
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            guard let address = current.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  current.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  current.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            result.append((String(cString: buffer), String(cString: current.pointee.ifa_name)))
        }
        return result
    }
}
