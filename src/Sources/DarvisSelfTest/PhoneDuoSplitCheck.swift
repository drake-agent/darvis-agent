import Foundation
import DarvisCore

extension SelfTest {
    static func phoneDuoSplitCheck() throws {
        func check(_ ok: Bool, _ label: String) throws { if !ok { throw CheckError.failed("phone duo split: \(label)") } }
        let wide = (width: 900.0, height: 700.0), tall = (width: 700.0, height: 900.0)
        let side = (width: 852.0, height: 393.0), upright = (width: 393.0, height: 852.0)
        for size in [wide, tall] {
            for pref in [true, false] {
                for dismissed in [true, false] {
                    try check(PhoneLayout.decide(regularWidth: true, width: size.width, height: size.height,
                                                 deskFacePref: pref, deskDismissed: dismissed) == .split,
                              "regular \(size) pref \(pref) back \(dismissed) is the split")
                }
            }
        }
        try check(PhoneLayout.decide(regularWidth: false, width: side.width, height: side.height,
                                     deskFacePref: true, deskDismissed: false) == .deskFace,
                  "compact on its side with the pref on is the desk face")
        try check(PhoneLayout.decide(regularWidth: false, width: side.width, height: side.height,
                                     deskFacePref: true, deskDismissed: true) == .single,
                  "compact on its side after back is the one conversation")
        try check(PhoneLayout.decide(regularWidth: false, width: side.width, height: side.height,
                                     deskFacePref: false, deskDismissed: false) == .single,
                  "compact on its side with the pref off is the one conversation")
        for pref in [true, false] {
            try check(PhoneLayout.decide(regularWidth: false, width: upright.width, height: upright.height,
                                         deskFacePref: pref, deskDismissed: false) == .single,
                      "compact upright pref \(pref) is the one conversation")
        }
        let largePhoneSide = (width: 932.0, height: 430.0)
        try check(PhoneLayout.decide(regularWidth: true, regularHeight: false, width: largePhoneSide.width, height: largePhoneSide.height,
                                     deskFacePref: true, deskDismissed: false) == .deskFace,
                  "landscape large iPhone with deskFacePref on shows desk face, not split")
        try check(PhoneLayout.decide(regularWidth: true, regularHeight: false, width: largePhoneSide.width, height: largePhoneSide.height,
                                     deskFacePref: false, deskDismissed: false) == .single,
                  "landscape large iPhone with deskFacePref off stays single, not split")
        try check(PhoneLayout.decide(regularWidth: false, width: 500, height: 500, deskFacePref: true, deskDismissed: false) == .single,
                  "compact square is the one conversation")
        print("DARVIS_PHONE_DUO_SPLIT_OK: regular width+height is split, landscape iPhone never splits, compact keeps desk face and single rules")
    }
}
