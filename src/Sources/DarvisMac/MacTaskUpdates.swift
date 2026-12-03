import Foundation
import DarvisUI
import DarvisHost

@MainActor
final class MacTaskUpdates {
    private var task: Task<Void, Never>?
    private var fallback: Task<Void, Never>?

    func start(model: DarvisViewModel, host: HostClient? = nil) {
        guard task == nil else { return }
        task = Task { [weak model] in
            guard let host else { return }
            for await _ in host.changes() {
                guard let model else { return }
                model.refresh()
            }
        }
        fallback = Task { [weak model] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let model else { return }
                model.refresh()
            }
        }
    }

    deinit { task?.cancel(); fallback?.cancel() }
}
