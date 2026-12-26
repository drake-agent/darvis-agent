import Foundation
import DarvisCore

public struct HealthACPWorker: Sendable, Equatable {
    public let name: String
    public let settingsValid: Bool
    public let executableFound: Bool
    public init(name: String, settingsValid: Bool, executableFound: Bool) {
        self.name = name; self.settingsValid = settingsValid; self.executableFound = executableFound
    }

    public static func live(_ workers: [ACPWorker] = ACPWorkers.all()) -> [HealthACPWorker] {
        workers.map { worker in
            HealthACPWorker(name: worker.name, settingsValid: ACPWorker.refusal(worker, others: workers.filter { $0.id != worker.id }) == nil,
                            executableFound: HostClient.acpExecutable(worker) != nil)
        }
    }
}

public extension HealthProbes {
    func acpWorkers() async -> [HealthACPWorker] { [] }
}

extension HealthCheck {
    public static func acpRow(_ worker: HealthACPWorker) -> HealthItem {
        let id = "acp." + worker.name.lowercased()
        let title = "ACP 에이전트 · \(worker.name)"
        guard worker.settingsValid else {
            return HealthItem(machine: "local", id: id, title: title, state: .blocked, detail: "설정을 쓸 수 없어요", fix: "설정 → ACP 에이전트에서 고치거나 지우기")
        }
        guard worker.executableFound else {
            return HealthItem(machine: "local", id: id, title: title, state: .blocked, detail: "실행 파일 없음", fix: "설치하거나 설정 → ACP 에이전트에서 경로 고치기")
        }
        return HealthItem(machine: "local", id: id, title: title, state: .ok, detail: "실행 파일 있음 · 로그인은 확인하지 않아요", fix: nil)
    }
}
