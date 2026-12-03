import Foundation
import CoreServices
import EventKit
import AppKit
import DarvisCore
import DarvisHost

final class TriggerWatcher: @unchecked Sendable {
    private let triggers: EventTriggers
    private let lock = NSLock()
    private var streams: [String: FSEventStreamRef] = [:]
    private var boxes: [String: Box] = [:]
    private var loop: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private let queue = DispatchQueue(label: "app.darvis.triggers.fsevents")

    final class Box: @unchecked Sendable {
        let handle: @Sendable ([String], Bool) -> Void
        init(_ handle: @escaping @Sendable ([String], Bool) -> Void) { self.handle = handle }
    }

    init(triggers: EventTriggers) { self.triggers = triggers }

    deinit { stop() }

    func start(pumpEvery: Duration = .seconds(5)) {
        guard lock.withLock({ loop == nil }) else { return }
        let triggers = self.triggers
        let task = Task { [weak self] in
            await triggers.launch()
            await self?.syncStreams()
            var tick = 0
            while !Task.isCancelled {
                await triggers.pump()
                if tick % 3 == 0 { await triggers.tickCalendar() }
                await triggers.poll()
                await self?.syncStreams()
                tick += 1
                try? await Task.sleep(for: pumpEvery)
            }
        }
        lock.withLock { loop = task }
        observers.append(NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: MacCalendar.store, queue: nil) { _ in
            Task { await triggers.calendarChanged() }
        })
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { _ in
            Task { await triggers.tickCalendar(); await triggers.poll(force: true); await triggers.rescanFolders() }
        })
    }

    func stop() {
        lock.withLock {
            loop?.cancel(); loop = nil
            for stream in streams.values { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
            streams = [:]; boxes = [:]
        }
        for observer in observers { NotificationCenter.default.removeObserver(observer); NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers = []
    }

    func syncStreams() async {
        let folders = Set(await triggers.triggers().compactMap { trigger -> String? in
            if case .folder(let path, _) = trigger.source, !trigger.ended { return path }
            return nil
        })
        let triggers = self.triggers
        lock.withLock {
            for (path, stream) in streams where !folders.contains(path) {
                FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
                streams[path] = nil; boxes[path] = nil
            }
            for path in folders where streams[path] == nil {
                let box = Box { paths, rescan in
                    Task { if rescan { await triggers.rescanFolders() } else { await triggers.folderChanged(paths) } }
                }
                var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(), retain: nil, release: nil, copyDescription: nil)
                let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
                guard let stream = FSEventStreamCreate(nil, Self.callback, &context, [path] as CFArray,
                                                       FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 1.0, flags) else { continue }
                FSEventStreamSetDispatchQueue(stream, queue)
                guard FSEventStreamStart(stream) else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); continue }
                streams[path] = stream; boxes[path] = box
            }
        }
    }

    private static let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
        guard let info else { return }
        let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
        let list = (unsafeBitCast(paths, to: NSArray.self) as? [String]) ?? []
        let rescanMask = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
                                | kFSEventStreamEventFlagRootChanged)
        var rescan = false
        for index in 0..<count where flags[index] & rescanMask != 0 { rescan = true }
        box.handle(list.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().standardizedFileURL.path }, rescan)
    }
}
