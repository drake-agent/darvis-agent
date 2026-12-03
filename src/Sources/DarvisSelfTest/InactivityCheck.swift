import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func inactivityCheck() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-inactivity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("inactivity-fixture")
        try Data(inactivityFixture.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        var warm = ChildProcess.Command(executable: script, arguments: [], environment: [:], input: Data())
        warm.directory = root
        _ = await ChildProcess.executeLocal(warm, timeout: 60)
        for mode in ["respond", "ignore"] {
            let directory = root.appendingPathComponent(mode)
            let store = try TaskStore(directory: directory)
            let host = HostClient(store: store, codexExecutable: script, allowedProjects: [directory],
                                  approvalDirectory: directory, codexInactivityTimeout: 10, codexInterruptGrace: 2)
            let task = try await host.submit(.init(kind: .codex, prompt: mode, projectPath: directory.path))
            var final: TaskRecord?
            var polls = 0
            while final == nil, polls < 4500 {
                if let record = await store.get(task.id), record.status.isTerminal { final = record; break }
                polls += 1
                try await Task.sleep(for: .milliseconds(20))
            }
            let ended = Date()
            let record = try unwrapOrFail(final, "\(mode): turn ended")
            try require(record.status == .unknown && record.error?.contains("응답이 없어 중단") == true,
                        "\(mode): silent turn reports inactivity")
            let interrupted = directory.appendingPathComponent("interrupted")
            try require(FileManager.default.fileExists(atPath: interrupted.path), "\(mode): interrupt sent before termination")
            let pulses = try String(contentsOf: interrupted, encoding: .utf8)
            try require(pulses == "15", "\(mode): active output holds deadline (interrupt after \(pulses) of 15 pulses)")
            let sentAt = try FileManager.default.attributesOfItem(atPath: interrupted.path)[.modificationDate] as? Date
            try require(ended.timeIntervalSince(sentAt ?? .distantPast) < 8, "\(mode): interrupt grace bounded")
            let pid = Int32(try String(contentsOf: directory.appendingPathComponent("fixture.pid"), encoding: .utf8))!
            try require(Darwin.kill(pid, 0) == -1 && errno == ESRCH, "\(mode): fixture process reaped")
            let log = try String(contentsOf: directory.appendingPathComponent("logs/codex.log"), encoding: .utf8)
            try require(log.contains("not json"), "\(mode): non-JSON stdout retained")
        }
        print("DARVIS_INACTIVITY_OK")
    }

    static var inactivityFixture: String { #"""
#!/usr/bin/python3
import json,sys,pathlib,os,time,threading
pathlib.Path('fixture.pid').write_text(str(os.getpid()))
def emit(v): print(json.dumps(v),flush=True)
sent=0
def pulses():
    global sent
    print('not json',flush=True)
    for _ in range(15):
        time.sleep(1)
        emit({'method':'item/agentMessage/delta','params':{'threadId':'thread','turnId':'turn','delta':'a'}})
        sent+=1
mode=''
for line in sys.stdin:
    v=json.loads(line); method=v.get('method')
    if method=='initialized': continue
    if method=='initialize': emit({'id':v['id'],'result':{}})
    elif method=='thread/start': emit({'id':v['id'],'result':{'thread':{'id':'thread'}}})
    elif method=='turn/start':
        mode=v['params']['input'][0]['text']
        emit({'id':v['id'],'result':{'turn':{'id':'turn'}}})
        threading.Thread(target=pulses,daemon=True).start()
    elif method=='turn/interrupt':
        pathlib.Path('interrupted').write_text(str(sent))
        if mode=='respond':
            emit({'id':v['id'],'result':{}})
            emit({'method':'turn/completed','params':{'threadId':'thread','turn':{'id':'turn','status':'interrupted'}}})
            break
"""# }
}
