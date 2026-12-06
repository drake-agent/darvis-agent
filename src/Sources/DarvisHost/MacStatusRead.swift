import Foundation
import Darwin
import DarvisCore

package enum MacStatusRead {
    package static let window: Duration = .milliseconds(500)

    package static func read(window: Duration = MacStatusRead.window) async throws -> MacStatus {
        guard let first = cpuTicks() else { throw DarvisError.unsupported("Mac 상태 읽기 실패") }
        try await Task.sleep(for: window)
        guard let second = cpuTicks(), let ram = ramUsed() else { throw DarvisError.unsupported("Mac 상태 읽기 실패") }
        let busy = Double(second.busy &- first.busy), total = busy + Double(second.idle &- first.idle)
        let cpu = total > 0 ? min(100, max(0, busy / total * 100)) : 0
        let installed = ProcessInfo.processInfo.physicalMemory
        return MacStatus(cpuPercent: cpu, ramUsedBytes: min(ram, installed), ramTotalBytes: installed)
    }

    private static func cpuTicks() -> (busy: UInt64, idle: UInt64)? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        let ticks = info.cpu_ticks
        let busy = UInt64(ticks.0) + UInt64(ticks.1) + UInt64(ticks.3)
        return (busy, UInt64(ticks.2))
    }

    private static func ramUsed() -> UInt64? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        var pageSize: vm_size_t = 0
        guard host_page_size(mach_host_self(), &pageSize) == KERN_SUCCESS, pageSize > 0 else { return nil }
        let app = UInt64(stats.internal_page_count) &- min(UInt64(stats.purgeable_count), UInt64(stats.internal_page_count))
        let pages = app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return pages * UInt64(pageSize)
    }
}
