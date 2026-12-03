import Foundation
import Observation
import SwiftUI
import CryptoKit
import DarvisCore

@MainActor @Observable
public final class PhoneCourierModel {
    public enum Local: Equatable { case sending, sent, declined, failed(String) }

    public private(set) var items: [CourierPhone.Item] = []
    public private(set) var local: [String: Local] = [:]
    public private(set) var computer: UUID?
    public private(set) var pin: CourierPhone.Pin?
    @ObservationIgnored private var enrollKey: (id: String, key: SecureEnclave.P256.Signing.PrivateKey)?
    public private(set) var enrollFingerprint: String?
    @ObservationIgnored public var send: ((String, Data) async throws -> Void)?
    @ObservationIgnored private var previewing = false
    @ObservationIgnored private var finishedAt: [String: Date] = [:]

    public init() {}

    public init(preview kind: CourierPhone.Kind, now: Date = Date()) {
        previewing = true
        let authority = P256.KeyAgreement.PrivateKey().publicKey.x963Representation.base64EncodedString()
        let expires = Int64(now.timeIntervalSince1970) + 600
        switch kind {
        case .enroll:
            items = [CourierPhone.Item(ask: CourierPhone.Ask(kind: .enroll, id: String(repeating: "a", count: 32), expiresAt: expires,
                                                             authorityKey: authority, keyVersion: 1), state: .open)]
            enrollFingerprint = CourierPhone.fingerprint(P256.Signing.PrivateKey().publicKey.x963Representation)
        case .secret:
            items = [CourierPhone.Item(ask: CourierPhone.Ask(kind: .secret, id: String(repeating: "b", count: 32), expiresAt: expires,
                                                             label: "asc-api-key-p8-darvis-testflight-internal-upload", name: "App Store Connect API 키", agent: "Claude Code", // copy:fixture
                                                             why: "TestFlight 내부 테스트 업로드", source: "https://appstoreconnect.apple.com/access/integrations/api", // copy:fixture
                                                             aad: Data("aad".utf8).base64EncodedString()), state: .open)]
            pin = CourierPhone.Pin(authorityKey: authority, keyVersion: 1, recoveryKey: nil, phoneKey: Data(), phonePublicKey: Data(), enrolledAt: now)
        }
    }

    public func select(_ computer: UUID?) {
        guard !previewing, computer != self.computer else { return }
        self.computer = computer
        items = []; local = [:]; finishedAt = [:]; enrollKey = nil; enrollFingerprint = nil
        pin = computer.flatMap(CourierPhoneKeys.pin(for:))
    }

    public func update(_ next: [CourierPhone.Item]?, now: Date = Date()) {
        guard !previewing else { return }
        if let next, let computer, let committed = CourierPhoneKeys.settle(next, for: computer) { pin = committed }
        let next = next ?? []
        if next != items { items = next }
        let ids = Set(next.map(\.id))
        local = local.filter { ids.contains($0.key) }
        for item in next where item.state == .stored || item.state == .failed {
            guard local[item.id] != nil else { continue }
            let since = finishedAt[item.id] ?? now
            finishedAt[item.id] = since
            if now.timeIntervalSince(since) >= CourierPhone.showFinished { local[item.id] = nil }
        }
        finishedAt = finishedAt.filter { ids.contains($0.key) }
        if let enrollKey, !ids.contains(enrollKey.id) { self.enrollKey = nil; enrollFingerprint = nil }
    }

    public var shown: CourierPhone.Item? {
        items.first { $0.state == .open && local[$0.id] == nil } ?? items.first { local[$0.id] != nil && local[$0.id] != .declined }
    }

    public func prepareEnroll(_ ask: CourierPhone.Ask) {
        guard !previewing, ask.kind == .enroll, enrollKey?.id != ask.id else { return }
        guard let key = try? CourierPhoneKeys.newKey() else { enrollFingerprint = nil; return }
        enrollKey = (ask.id, key)
        enrollFingerprint = CourierPhone.fingerprint(key.publicKey.x963Representation)
    }

    public func enroll(_ ask: CourierPhone.Ask) async {
        guard !previewing, let computer, let send, let key = enrollKey, key.id == ask.id else {
            local[ask.id] = .failed("Face ID 필요"); return
        }
        local[ask.id] = .sending
        do {
            nonisolated(unsafe) let signing = key.key
            let made = try await Task.detached { try CourierPhoneKeys.enroll(ask, key: signing) }.value
            try CourierPhoneKeys.addPending(CourierPhone.PendingPin(askID: ask.id, pin: made.pin), for: computer)
            try await send(ask.id, made.answer)
            local[ask.id] = .sent
        } catch {
            local[ask.id] = .failed(Self.words(error))
        }
    }

    public func submit(_ ask: CourierPhone.Ask, value: String) async {
        guard !previewing, let send else { return }
        guard let pin else { local[ask.id] = .failed("Courier 연결 필요"); return }
        var bytes = Data(value.utf8)
        local[ask.id] = .sending
        do {
            let answer = try await Task.detached { [bytes] in
                var copy = bytes
                return try CourierPhoneKeys.seal(ask, value: &copy, pin: pin)
            }.value
            bytes.resetBytes(in: 0..<bytes.count)
            try await send(ask.id, answer)
            local[ask.id] = .sent
        } catch {
            bytes.resetBytes(in: 0..<bytes.count)
            local[ask.id] = .failed(Self.words(error))
        }
    }

    public func decline(_ ask: CourierPhone.Ask) async {
        guard !previewing, let send else { return }
        local[ask.id] = .declined
        try? await send(ask.id, CourierPhone.declineAnswer(ask.id))
    }

    public func status(_ item: CourierPhone.Item) -> String? {
        switch (local[item.id], item.state) {
        case (_, .stored): return item.ask.kind == .enroll ? "연결됨" : "저장됨"
        case (_, .failed): return "\(item.ask.kind == .enroll ? "연결" : "넣기") 실패 · \(item.code ?? "")"
        case (.sending?, _): return "보내는 중"
        case (.sent?, _): return "보냄"
        case (.failed(let words)?, _): return words
        default: return nil
        }
    }

    private static func words(_ error: Error) -> String {
        switch error {
        case CourierPhone.Failure.notEnrolled: return "Courier 연결 필요"
        case CourierPhone.Failure.empty: return "키 없음"
        case CourierPhone.Failure.tooLong: return "키가 너무 김"
        case CourierPhoneKeys.Failure.noEnclave: return "Face ID 필요"
        case CourierPhoneKeys.Failure.saveFailed: return "연결 저장 실패"
        default: return "보내기 실패"
        }
    }
}

public struct PhoneCourierCard: View {
    @Bindable var model: PhoneCourierModel

    public init(model: PhoneCourierModel) { self.model = model }

    public var body: some View {
        if let item = model.shown { CourierItemCard(model: model, item: item).id(item.id) }
    }
}

private struct CourierItemCard: View {
    @Bindable var model: PhoneCourierModel
    let item: CourierPhone.Item
    @State private var value = ""
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: DarvisSpace.regular.value) {
            switch item.ask.kind {
            case .enroll: enroll(item)
            case .secret: secret(item)
            }
        }
        .darvisPadding(.roomy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: DarvisRadius.card.value, style: .continuous).fill(DarvisTheme.cardFill(for: scheme)))
        .darvisPadding(.horizontal, .regular)
        .padding(.bottom, DarvisSpace.compact.value)
        .task { if item.ask.kind == .enroll { model.prepareEnroll(item.ask) } }
        .onDisappear { value = "" }
    }

    @ViewBuilder private func enroll(_ item: CourierPhone.Item) -> some View {
        let ask = item.ask
        header(title: "Courier 연결", detail: "Mac 화면 숫자와 비교", item: item)
        VStack(alignment: .leading, spacing: DarvisSpace.compact.value) {
            fingerprint("Mac", Data(base64Encoded: ask.authorityKey ?? "").map(CourierPhone.fingerprint) ?? "—")
            fingerprint("이 iPhone", model.enrollFingerprint ?? "—")
        }
        if item.state == .open, model.local[ask.id] == nil || isFailed(ask.id) {
            buttons(later: { Task { await model.decline(ask) } },
                    primary: DecisionAction("연결", accessibilityLabel: "Courier 연결", isEnabled: model.enrollFingerprint != nil) {
                        Task { await model.enroll(ask) }
                    })
        }
    }

    @ViewBuilder private func secret(_ item: CourierPhone.Item) -> some View {
        let ask = item.ask
        header(title: "\(ask.name ?? ask.label ?? "") 넣기", label: ask.label,
               detail: [ask.agent, ask.why].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "), item: item)
        if model.pin == nil {
            Text("먼저 Courier 연결 필요").font(.callout).foregroundStyle(DarvisTheme.attention(for: scheme))
        } else if item.state == .open, model.local[ask.id] == nil || isFailed(ask.id) {
            SecureField("여기에 붙여넣기", text: $value)
                .textContentType(.password)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
                .privacySensitive()
                .darvisPadding(.regular)
                .background(RoundedRectangle(cornerRadius: DarvisRadius.field.value, style: .continuous).fill(DarvisTheme.canvas(for: scheme)))
            if let source = ask.source.flatMap(URL.init(string:)) {
                Link("어디서 받나요?", destination: source).font(.callout)
            }
            buttons(later: { value = ""; Task { await model.decline(ask) } },
                    primary: DecisionAction("Face ID로 넣기", accessibilityLabel: "\(ask.name ?? "") 넣기", isEnabled: !value.isEmpty) {
                        let typed = value
                        value = ""
                        Task { await model.submit(ask, value: typed) }
                    })
        }
    }

    private func header(title: String, label: String? = nil, detail: String, item: CourierPhone.Item) -> some View {
        HStack(alignment: .top, spacing: DarvisSpace.compact.value) {
            Image(systemName: "key.fill").foregroundStyle(DarvisTheme.accent(for: scheme)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: DarvisSpace.hairline.value) {
                Text(verbatim: title).font(.headline).foregroundStyle(.primary).lineLimit(1)
                if let label, !label.isEmpty {
                    Text(verbatim: label).font(.system(.caption, design: .monospaced)).foregroundStyle(.darvisSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.callout).foregroundStyle(.darvisSecondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
            if let status = model.status(item) {
                Text(verbatim: status).font(.caption.weight(.semibold)).foregroundStyle(.darvisSecondary).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func fingerprint(_ who: String, _ value: String) -> some View {
        HStack {
            Text(verbatim: who).font(.callout).foregroundStyle(.darvisSecondary)
            Spacer(minLength: DarvisSpace.compact.value)
            Text(verbatim: value).font(.system(.callout, design: .monospaced).weight(.semibold)).foregroundStyle(.primary)
        }
        .accessibilityElement(children: .combine)
    }

    private func buttons(later: @escaping () -> Void, primary: DecisionAction) -> some View {
        DecisionButtons(secondary: [DecisionAction("나중에", action: later)], primary: primary, leading: { Spacer(minLength: 0) })
    }

    private func isFailed(_ id: String) -> Bool {
        if case .failed? = model.local[id] { return true }
        return false
    }
}

extension DarvisViewModel {
    public func pairedCourierAsks() async -> [CourierPhone.Item]? {
        guard let remoteClient else { return nil }
        return try? await remoteClient.courierAsks()
    }

    public func answerPairedCourier(_ id: String, _ answer: Data) async throws {
        guard let remoteClient else { throw DarvisError.unsupported("Mac 연결 필요") }
        try await remoteClient.courierAnswer(id: id, answer: answer)
    }
}
