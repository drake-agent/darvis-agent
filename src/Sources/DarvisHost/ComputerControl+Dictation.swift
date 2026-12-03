import DarvisCore

extension ComputerControl {
    public func typeDictation(_ text: String, into target: DictationFrontApp?, since: Int? = nil,
                              frontProcessID: @escaping @Sendable () async -> Int32?) async -> DictationTypeResult {
        let expected = target?.processID
        let owner = ScreenWorkOwner.oneShot(label: "받아쓰기")
        let outcome = try? await performCall(.type(text), confirm: nil, owner: owner, stillTarget: { await frontProcessID() == expected },
                                             since: since, dictation: true)
        if outcome?.success == true { return .typed }
        if outcome?.text == Self.appChanged { return .appSwitched }
        return outcome?.text.contains("비밀번호") == true ? .passwordField : .noField
    }
}
