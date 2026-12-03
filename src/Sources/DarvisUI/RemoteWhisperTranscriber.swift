#if os(macOS)
import Foundation
import DarvisCore

@MainActor
package final class RemoteWhisperTranscriber {
    private var run: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var completion: ((Result<ThoughtPieceText, Error>) -> Void)?
    private var generation = 0
    package var executable: URL?
    package var afconvert = URL(fileURLWithPath: "/usr/bin/afconvert")
    package var limits: (plain: TimeInterval, words: TimeInterval) = (45, 110)

    package init() {}

    package func transcribe(_ audio: URL, completion: @escaping (Result<String, Error>) -> Void) {
        transcribe(audio, words: false) { completion($0.map(\.text)) }
    }

    package func transcribe(_ audio: URL, words: Bool, completion: @escaping (Result<ThoughtPieceText, Error>) -> Void) {
        cancel()
        self.completion = completion
        let current = generation
        let machine = MachineRegistry.machine(for: .localModel)
        guard machine != nil || executable != nil else { finish(.failure(WhisperFailure.connection)); return }
        let studioPython = machine?.python ?? "python3"
        let languages = SpeechLanguages.current().joined(separator: ",")
        let local = machine?.isThisMac() == true && machine?.pythonBin != nil
            && FileManager.default.isExecutableFile(atPath: studioPython)
        let source = audio, afconvert = afconvert
        Task { [weak self] in
            let upload: URL
            if local {
                upload = source
            } else {
                upload = await Self.compact(source, afconvert: afconvert) ?? source
            }
            await MainActor.run { [weak self] in
                guard let self, current == self.generation else { return }
                self.start(upload: upload, local: local, languages: languages, words: words, studioPython: studioPython, generation: current)
            }
        }
    }

    private func start(upload: URL, local: Bool, languages: String, words: Bool, studioPython: String, generation started: Int) {
        do {
            let size = try upload.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size > 0, size <= 64 * 1_024 * 1_024 else { throw WhisperFailure.recording }
            let executable: URL, arguments: [String]
            if let test = self.executable {
                executable = test
                arguments = [languages] + (words ? ["words"] : [])
            } else if local {
                executable = URL(fileURLWithPath: studioPython)
                arguments = ["-c", Self.program, languages] + (words ? ["words"] : [])
            } else {
                let host = MachineRegistry.host(for: .localModel)
                guard Machine.isValidHost(host) else { throw WhisperFailure.connection }
                executable = SSHCommand.executable
                arguments = SSHCommand.arguments(host: host, remote: [
                    studioPython + " -c " + ShellCommand.quoted(Self.program) + " " + ShellCommand.quoted(languages) + (words ? " words" : "")],
                    connectTimeout: 5, noTTY: true, keepAlive: true, strictHostKey: true)
            }
            var command = ChildProcess.Command(executable: executable, arguments: arguments,
                                               environment: ProcessInfo.processInfo.environment, input: Data())
            command.inputFile = upload
            command.discardsStderr = true
            let limit = words ? limits.words : limits.plain
            run = Task { [weak self] in
                let (status, output) = await ChildProcess.spawn(command, timeout: limit + 5)
                let data = Data(output.utf8)
                guard let self, started == self.generation else { return }
                guard status == 0 else {
                    self.finish(.failure(WhisperFailure.connection)); return
                }
                guard let result = try? JSONDecoder().decode(Transcript.self, from: data),
                      result.text.utf8.count <= 12_000 else {
                    self.finish(.failure(WhisperFailure.recognition)); return
                }
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.finish(.success(ThoughtPieceText(text: text, words: words ? Self.words(data) : nil)))
            }
            timeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(limit)) } catch { return }
                guard let self, started == self.generation else { return }
                self.finish(.failure(WhisperFailure.timeout))
            }
        } catch { finish(.failure(error)) }
    }

    package nonisolated static func compact(_ audio: URL, afconvert: URL, timeout: TimeInterval = 30) async -> URL? {
        let output = audio.deletingLastPathComponent().appendingPathComponent("upload.caf")
        let command = ChildProcess.Command(executable: afconvert, arguments: ["-f", "caff", "-d", "LEI16@16000", "-c", "1", audio.path, output.path],
                                           environment: ProcessInfo.processInfo.environment, input: Data())
        let (status, _) = await ChildProcess.executeLocal(command, timeout: timeout)
        return status == 0 ? output : nil
    }

    package func cancel() {
        generation += 1
        timeout?.cancel()
        timeout = nil
        run?.cancel()
        run = nil
        completion = nil
    }

    private func finish(_ result: Result<ThoughtPieceText, Error>) {
        let completion = completion
        cancel()
        completion?(result)
    }

    private struct Transcript: Decodable { let text: String }

    nonisolated static func words(_ data: Data) -> [ThoughtWord]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object["words"] as? [[Any]] else { return nil }
        var words: [ThoughtWord] = []
        for row in rows {
            guard row.count == 3, let text = row[0] as? String, let start = (row[1] as? NSNumber)?.doubleValue,
                  let end = (row[2] as? NSNumber)?.doubleValue else { return nil }
            words.append(ThoughtWord(text: text, start: start, end: end))
        }
        return words
    }

    private static let program = #"""
import os, sys, tempfile, json, signal
def stop(*_):
    raise SystemExit(1)
for sig in (signal.SIGTERM, signal.SIGHUP, signal.SIGALRM):
    signal.signal(sig, stop)
# argv[2] == "words" (생각 녹음): word timings too, with room for a model load when the server has none.
words = len(sys.argv) > 2 and sys.argv[2] == "words"
signal.alarm(100 if words else 40)
os.environ["PATH"] = os.path.dirname(sys.executable) + ":" + os.environ.get("PATH", "")
os.environ["HF_HUB_OFFLINE"] = "1"
languages = [code for code in (sys.argv[1] if len(sys.argv) > 1 else "ko,en").split(",") if code.isalpha() and len(code) <= 3][:10] or ["ko", "en"]
audio = sys.stdin.buffer.read(64 * 1024 * 1024 + 1)
if not audio or len(audio) > 64 * 1024 * 1024:
    raise SystemExit(2)
# A resident server keeps the model loaded; without it, load the model for this request.
import socket, struct
text = None
timed = None
try:
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    client.connect(os.path.expanduser("~/Library/Application Support/Darvis/whisper/whisper.sock"))
except OSError:
    client = None
if client is not None:
    with client:
        header = json.dumps({"languages": languages, "words": True} if words else {"languages": languages}).encode()
        client.sendall(b"DVW2" + struct.pack(">I", len(header)) + header + struct.pack(">Q", len(audio)) + audio)
        reply = b""
        while not reply.endswith(b"\n") and len(reply) <= (131072 if words else 16384):
            chunk = client.recv(65536)
            if not chunk:
                break
            reply += chunk
    reply = json.loads(reply)
    if not isinstance(reply.get("text"), str):
        raise SystemExit(4)
    # An older server has no "words": this piece is written down here instead.
    if not words or isinstance(reply.get("words"), list):
        text = reply["text"]
        timed = reply.get("words") if words else None
with tempfile.TemporaryDirectory(prefix="darvis-whisper-") as directory:
    if text is None:
        path = os.path.join(directory, "input.caf")
        with open(path, "wb") as stream:
            stream.write(audio)
        import mlx_whisper
        from huggingface_hub import snapshot_download
        model = snapshot_download("mlx-community/whisper-large-v3-mlx", local_files_only=True)
        extra = {"word_timestamps": True} if words else {}
        result = mlx_whisper.transcribe(path, path_or_hf_repo=model, language=None, task="transcribe", temperature=0,
            condition_on_previous_text=False, verbose=None, hallucination_silence_threshold=2, **extra)
        if result.get("language") not in languages:
            result = mlx_whisper.transcribe(path, path_or_hf_repo=model, language=languages[0], task="transcribe", temperature=0,
                condition_on_previous_text=False, verbose=None, hallucination_silence_threshold=2, **extra)
        kept = [segment for segment in result.get("segments", []) if segment.get("no_speech_prob", 0) < 0.6]
        text = "".join(segment["text"] for segment in kept).strip()
        if words:
            timed = [[word["word"].strip(), float(word["start"]), float(word["end"])]
                for segment in kept for word in segment.get("words", []) if word.get("word", "").strip()]
    del audio
    if len(text.encode("utf-8")) > 12000:
        raise SystemExit(3)
    payload = json.dumps({"text": text, "words": timed} if timed is not None else {"text": text}, ensure_ascii=False)
    if len(payload.encode("utf-8")) > (120000 if words else 14000):
        raise SystemExit(3)
    print(payload)
"""#
}

enum WhisperFailure: LocalizedError {
    case permission, microphone, recording, connection, recognition, timeout, tooLong
    var errorDescription: String? {
        switch self {
        case .permission: return "마이크 권한 필요 · 시스템 설정"
        case .microphone: return "사용 가능한 마이크 없음 · 입력 장치 확인"
        case .recording: return "녹음 실패 · 마이크 확인 뒤 다시 말하기"
        case .connection: return "\(MachineRegistry.name(for: .localModel)) 받아쓰기 실패 · 연결 확인"
        case .recognition: return "음성 인식 결과 읽기 실패 · 다시 말하기"
        case .timeout: return "\(MachineRegistry.name(for: .localModel)) 받아쓰기 시간 지남 · 연결 확인 뒤 다시 말하기"
        case .tooLong: return "한 번에 2분까지 · 나눠서 다시 말하기"
        }
    }
}
#endif
