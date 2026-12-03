import DarvisCore

@MainActor
enum ShortcutConflicts {
    enum Owner: Equatable { case talk, textGrab, thought }

    private struct Held {
        let keyCode: UInt32
        let modifiers: UInt32
        let feature: String
    }

    static func refusal(_ candidate: TalkShortcut, for owner: Owner) -> String? {
        guard let held = held(except: owner).first(where: { $0.keyCode == candidate.keyCode && $0.modifiers == candidate.modifiers })
        else { return nil }
        return "\(candidate.display) · \(held.feature)에서 쓰는 중 · 다른 조합 누르기"
    }

    private static func held(except owner: Owner) -> [Held] {
        let stop = ThoughtShortcut.stop
        var keys = [Held(keyCode: stop.keyCode, modifiers: stop.modifiers, feature: "‘멈추기’")]
        if owner != .talk {
            let talk = TalkShortcut.Role.allCases.map { TalkShortcut.load($0) } + [TalkShortcut.legacyLetter]
            keys += talk.map { Held(keyCode: $0.keyCode, modifiers: $0.modifiers, feature: "말하기 단축키") }
        }
        if owner != .textGrab {
            let textGrab = TextGrabShortcutCenter.shared.current
            keys.append(Held(keyCode: textGrab.keyCode, modifiers: textGrab.modifiers, feature: "‘화면 글자 복사’"))
        }
        if owner != .thought {
            let thought = ThoughtShortcutCenter.shared.current
            keys.append(Held(keyCode: thought.keyCode, modifiers: thought.modifiers, feature: "‘생각 녹음’"))
        }
        keys.append(Held(keyCode: CallHotKey.keyCode, modifiers: CallHotKey.modifiers, feature: "‘통화 창 열기’"))
        keys.append(Held(keyCode: RedlineHotKey.keyCode, modifiers: RedlineHotKey.modifiers, feature: "‘리드라인’"))
        keys += WindowTilingHotKeys.keys.map {
            Held(keyCode: UInt32($0.keyCode), modifiers: WindowTilingHotKeys.modifiers, feature: "‘창 정리’")
        }
        return keys
    }
}
