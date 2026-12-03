import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func missionURLPolicyRegressCheck() throws {
        setbuf(stdout, nil)
        for (url, word) in [("https://www.beautyforum.kr/#/logout?next=home", "logout"), ("https://www.beautyforum.kr/#/settings?tab=profile", "settings"),
                            ("https://www.beautyforum.kr/#/p?action=logout", "검색 조건")] {
            do { _ = try MissionURLPolicy.check(url); throw CheckError.failed("hash route with a query accepted: \(url)") }
            catch let error as DarvisError { try require(error.localizedDescription.contains(word), "hash route refused with its query split off: \(url)") }
        }
        do { _ = try MissionURLPolicy.check("https://www.beautyforum.kr/#/p?q=hello%23world&action=logout"); throw CheckError.failed("encoded # hid a hash-route action") }
        catch let error as DarvisError { try require(error.localizedDescription.contains("검색 조건"), "an encoded # in a hash-route query does not hide the next item") }
        for url in ["https://www.beautyforum.kr/#/p?q=hello%26action=logout", "https://www.beautyforum.kr/개인정보-settings", "https://www.beautyforum.kr/보안-security", "https://www.beautyforum.kr/#/post/1?page=2"] {
            try require((try? MissionURLPolicy.check(url)) != nil, "article path or route still passes: \(url)")
        }
    }
}
