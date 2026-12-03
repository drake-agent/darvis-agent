import Foundation
import Darwin
import DarvisCore
import DarvisHost

extension SelfTest {
    static func missionURLPolicyCheck() async throws {
        setbuf(stdout, nil)
        for url in ["https://www.beautyforum.kr/post/1?page=2", "https://x.com/search?q=cushion", "https://www.google.com/search?q=delete",
                    "https://www.google.com/search?q=logout+tips", "https://www.beautyforum.kr/payments-guide/settingsy",
                    "https://www.beautyforum.kr/how-to-delete-facebook", "https://www.beautyforum.kr/news",
                    "https://www.beautyforum.kr/privacy-settings", "https://www.beautyforum.kr/security-news",
                    "https://www.beautyforum.kr/post#comments", "https://xn--3e0b707e.kr/", "https://short.link/abc", "https://site1.kr/"] {
            try urlPolicyAccepts(url)
        }

        let internalForms = ["https://127.1/", "https://127.0.1/", "https://0x7f.0.0.1/", "https://0x7f000001/", "https://2130706433/",
                             "https://017700000001/", "https://0177.0.0.1/", "https://127.000.000.001/", "https://0/", "https://8.8.8.8/",
                             "https://1.1.1.1/", "https://224.0.0.1/", "https://255.255.255.255/", "https://[::1]/",
                             "https://[::ffff:127.0.0.1]/", "https://[::ffff:7f00:1]/", "https://[fd00::1]/", "https://[fe80::1]/",
                             "https://[2606:4700::1111]/", "https://localhost./", "https://LOCALHOST/", "https://studio/",
                             "https://printer.local/", "https://router.home.arpa/", "https://svc.internal/", "https://a.test/",
                             "https://x.invalid/", "https://x.example/", "https://x.onion/"]
        for url in internalForms { try urlPolicyRefuses(url, "내부망") }
        for url in ["https://%31%32%37.0.0.1/", "https://１２７.０.０.１/"] { try urlPolicyRefuses(url, nil) }

        try urlPolicyRefuses("https://www.beautyforum.kr:8443/", "포트")
        try urlPolicyAccepts("https://www.beautyforum.kr:443/")

        for url in ["https://myaccount.google.com/", "https://MAIL.Google.com./mail/u/0", "https://login.live.com/"] { try urlPolicyRefuses(url, "메일") }
        for url in ["https://www.paypal.com/", "https://obank.kbstar.com/", "https://toss.im/", "https://www.worldbank.org/"] {
            try urlPolicyRefuses(url, "금융")
        }

        for segment in ["log-out", "Sign_Out", "Logout.php", "accounts", "my-account", "account-settings", "Settings.aspx", "payments"] {
            try urlPolicyRefuses("https://www.beautyforum.kr/a/\(segment)", segment)
        }
        for query in ["action=logout", "do=delete", "logout=1", "op=unsubscribe", "mode=settings"] {
            try urlPolicyRefuses("https://www.beautyforum.kr/p?\(query)", "검색 조건")
        }
        try urlPolicyRefuses("https://app.beautyforum.kr/#/settings", "settings")

        for segment in MissionURLPolicy.deniedSegments.sorted() {
            try urlPolicyRefuses("https://www.beautyforum.kr/a/\(segment.uppercased())/b", segment.uppercased())
        }

        let recorder = HostRecorder()
        let vetted = try await MissionURLPolicy.vet("https://Good.Beautyforum.KR./x", network: { await recorder.record($0) })
        let recorded = await recorder.hosts
        try require(vetted.path == "/x" && recorded == ["good.beautyforum.kr"], "vet passes a public name and calls the network check once with the normalized host")
        let refusedRecorder = HostRecorder()
        do {
            _ = try await MissionURLPolicy.vet("https://127.1/", network: { await refusedRecorder.record($0) })
            throw CheckError.failed("vet accepted https://127.1/")
        } catch is DarvisError {
            let none = await refusedRecorder.hosts
            try require(none.isEmpty, "vet refuses a refused URL without calling the network check")
        }
        do {
            _ = try await MissionURLPolicy.vet("https://evil.beautyforum.kr/", network: { host in
                if host == "evil.beautyforum.kr" { throw DarvisError.unsupported("resolves to 10.0.0.1") }
            })
            throw CheckError.failed("vet accepted a host the network check refused")
        } catch let error as DarvisError {
            try require(error.localizedDescription.contains("10.0.0.1"), "vet refuses when the network check throws")
        }

        for address in ["127.0.0.1", "100.64.0.1", "::ffff:127.0.0.1", "fd00::1", "fe80::1", "2002:7f00:1::"] {
            try require(!PublicSourceNetwork.isPublicAddress(address), "resolver check: \(address) is not public")
        }
        try require(PublicSourceNetwork.isPublicAddress("93.184.216.34"), "resolver check: 93.184.216.34 is public")
        print("DARVIS_MISSION_URL_POLICY_OK")
    }

    static func missionURLPolicyLiveCheck() async throws {
        setbuf(stdout, nil)
        let network: @Sendable (String) async throws -> Void = { try await MissionURLPolicy.checkNetwork(host: $0) }
        try urlPolicyAccepts("https://127.0.0.1.nip.io/")
        do {
            _ = try await MissionURLPolicy.vet("https://127.0.0.1.nip.io/", network: network)
            throw CheckError.failed("vet accepted 127.0.0.1.nip.io with the real resolver")
        } catch let error as DarvisError {
            try require(error.localizedDescription.contains("내부망"), "vet refuses a public name that resolves to loopback (내부망)")
        }
        let apple = try await MissionURLPolicy.vet("https://www.apple.com/", network: network)
        try require(apple.host == "www.apple.com", "vet passes www.apple.com with the real resolver")
        print("DARVIS_MISSION_URL_POLICY_LIVE_OK")
    }

    private static func urlPolicyRefuses(_ url: String, _ word: String?) throws {
        do {
            _ = try MissionURLPolicy.check(url)
            throw CheckError.failed("refused url accepted: \(url.prefix(60))")
        } catch let error as DarvisError {
            if let word, !error.localizedDescription.contains(word) {
                throw CheckError.failed("\(url.prefix(60)) refused without ‘\(word)’: \(error.localizedDescription)")
            }
            print("PASS: refused \(url.prefix(60))\(word.map { " (\($0))" } ?? "")")
        }
    }

    private static func urlPolicyAccepts(_ url: String) throws {
        do { _ = try MissionURLPolicy.check(url) }
        catch { throw CheckError.failed("accepted url refused: \(url.prefix(60)) — \(error.localizedDescription)") }
        print("PASS: accepted \(url.prefix(60))")
    }
}

private actor HostRecorder {
    private(set) var hosts: [String] = []
    func record(_ host: String) { hosts.append(host) }
}
