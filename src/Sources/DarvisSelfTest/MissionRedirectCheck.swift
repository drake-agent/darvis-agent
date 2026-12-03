import Foundation
import DarvisCore
import DarvisHost

extension SelfTest {
    static func missionRedirectCheck() async throws {
        setbuf(stdout, nil)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("darvis-mission-redirect-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let browser = LandingMissionBrowser(
            landings: ["https://short.example.kr/a": "https://127.0.0.1/admin",
                       "https://short.example.kr/b": "https://mail.google.com/mail/u/0",
                       "https://short.example.kr/c": "https://www.beautyforum.kr/a/LOGOUT",
                       "https://www.beautyforum.kr/post/3": "https://rebind.example.kr/x",
                       "https://short.link/abc": "https://www.beautyforum.kr/post/2"],
            scrolls: ["https://www.beautyforum.kr/post/1": "https://192.168.0.7/"])
        let finishText = "리다이렉트 검사를 마쳤어요."
        let scenario: [[String: Any]] = [
            ["tool": "define_table", "args": ["columns": ["이름"]]],
            ["tool": "open_page", "label": "l1-open", "args": ["url": "https://short.example.kr/a", "why": ""]],
            ["tool": "add_row", "label": "l1-row-landed", "args": ["cells": ["l1-landed"], "source_url": "https://127.0.0.1/admin", "quote": ""]],
            ["tool": "add_row", "label": "l1-row-requested", "args": ["cells": ["l1-requested"], "source_url": "https://short.example.kr/a", "quote": ""]],
            ["tool": "scroll_page", "label": "l1-scroll", "args": [String: Any]()],
            ["tool": "open_page", "label": "l2-open", "args": ["url": "https://short.example.kr/b", "why": ""]],
            ["tool": "open_page", "label": "l3-open", "args": ["url": "https://short.example.kr/c", "why": ""]],
            ["tool": "open_page", "label": "l4-open", "args": ["url": "https://www.beautyforum.kr/post/1", "why": ""]],
            ["tool": "scroll_page", "label": "l4-scroll", "args": [String: Any]()],
            ["tool": "add_row", "label": "l4-row", "args": ["cells": ["l4-scrolled"], "source_url": "https://192.168.0.7/", "quote": ""]],
            ["tool": "open_page", "label": "l5-requested", "args": ["url": "https://rebind.example.kr/", "why": ""]],
            ["tool": "open_page", "label": "l5-landed", "args": ["url": "https://www.beautyforum.kr/post/3", "why": ""]],
            ["tool": "open_page", "label": "l6-open", "args": ["url": "https://short.link/abc", "why": ""]],
            ["tool": "add_row", "label": "l6-row", "args": ["cells": ["l6-control"], "source_url": "https://www.beautyforum.kr/post/2", "quote": ""]],
            ["finish": finishText]]
        let run = try MissionRun(root: root, name: "redirect", scenario: scenario, browser: browser, mode: "chrome")
        let submitted = try await run.host.submit(.init(kind: .mission, prompt: "임무: 리다이렉트 검사", target: "Chrome"))
        let finished = try await run.waitTerminal(submitted.id)
        let replies = try run.replies()
        func reply(_ label: String) -> (success: Bool, text: String) {
            guard let body = replies[label]?["result"] as? [String: Any], let item = (body["contentItems"] as? [[String: Any]])?.first else { return (false, "") }
            return (body["success"] as? Bool ?? false, item["text"] as? String ?? "")
        }
        let marker = "PLANTED-SECRET-"
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) {
            do { try require(value, label) } catch { print("FAIL: \(label)"); failures.append(label) }
        }

        expect(reply("l6-open").success && reply("l6-open").text.contains(marker + "www.beautyforum.kr"),
               "L6 an allowed redirect (short.link → www.beautyforum.kr/post/2) still returns the page")
        expect(reply("l6-row").success, "L6 the allowed landed URL is citable as an add_row source")

        let l1 = reply("l1-open")
        expect(!l1.success && l1.text.contains("내부망") && !l1.text.contains(marker),
               "L1 landing on https://127.0.0.1/admin is a failed reply with the 내부망 reason and no page content")
        expect(!reply("l1-row-landed").success, "L1 the denied landed URL is not an add_row source")
        expect(!reply("l1-row-requested").success, "L1 the requested URL of a denied landing is not an add_row source")
        expect(!reply("l1-scroll").success && reply("l1-scroll").text.contains("먼저 open_page"),
               "L1 scroll after a denied landing says open a page first")

        let l2 = reply("l2-open")
        expect(!l2.success && l2.text.contains("메일") && !l2.text.contains(marker),
               "L2 landing on mail.google.com is a failed reply with the 메일 reason and no page content")

        let l3 = reply("l3-open")
        expect(!l3.success && l3.text.contains("LOGOUT") && !l3.text.contains(marker),
               "L3 landing on a /a/LOGOUT path is a failed reply naming LOGOUT and no page content")

        expect(reply("l4-open").success && reply("l4-open").text.contains(marker + "www.beautyforum.kr"),
               "L4 an allowed page without a redirect opens")
        let l4 = reply("l4-scroll")
        expect(!l4.success && l4.text.contains("내부망") && !l4.text.contains(marker + "192"),
               "L4 scroll that lands on https://192.168.0.7/ is a failed reply with the 내부망 reason and no page content")
        expect(!reply("l4-row").success, "L4 the scrolled-to denied URL is not an add_row source")

        let opens = await browser.opens
        expect(!reply("l5-requested").success && !opens.contains("https://rebind.example.kr/"),
               "L5 a requested host the network check refuses never reaches the browser")
        let l5 = reply("l5-landed")
        expect(!l5.success && !l5.text.contains(marker), "L5 a landed host the network check refuses is a failed reply without page content")

        let hosts = await browser.checkedHosts
        expect(["short.example.kr", "www.beautyforum.kr", "short.link", "rebind.example.kr"].allSatisfy(hosts.contains),
               "L7 the network check runs for requested and landed hosts that passed check")
        expect(!hosts.contains { ["127.0.0.1", "192.168.0.7", "mail.google.com"].contains($0) },
               "L7 the network check never runs for hosts check refuses")
        expect(finished.status == .completed && finished.result == finishText,
               "L7 the mission still completes with its final answer")

        guard failures.isEmpty else { throw CheckError.failed("mission redirect: \(failures.count) failed: \(failures.joined(separator: "; "))") }
        print("DARVIS_MISSION_REDIRECT_OK")
    }
}

private actor LandingMissionBrowser: MissionBrowser {
    private let landings: [String: String]
    private let scrolls: [String: String]
    private(set) var opens: [String] = []
    private(set) var checkedHosts: [String] = []
    private var current: String?

    init(landings: [String: String], scrolls: [String: String]) { self.landings = landings; self.scrolls = scrolls }

    func checkNetwork(host: String) async throws {
        checkedHosts.append(host)
        if host == "rebind.example.kr" { throw DarvisError.unsupported("열지 않았어요: rebind.example.kr 내부망") }
    }

    func open(_ url: URL, note: String) async throws -> MissionPage {
        opens.append(url.absoluteString)
        let landed = landings[url.absoluteString] ?? url.absoluteString
        current = landed
        return Self.page(landed)
    }

    func scroll() async throws -> MissionPage {
        let from = current ?? ""
        let next = scrolls[from] ?? from
        current = next
        return Self.page(next)
    }

    func mark(quote: String, label: String) async throws -> Bool { false }
    func note(_ text: String, count: Int?, countLabel: String?) async throws -> Bool { false }
    func release(_ note: String) async {}

    private static func page(_ url: String) -> MissionPage {
        let host = URL(string: url)?.host ?? "none"
        let secret = "PLANTED-SECRET-\(host)"
        return MissionPage(url: url, title: "\(secret) 제목", text: "\(secret) 본문이에요.",
                           links: [.init(text: "\(secret) 링크", href: url)], truncated: false, atEnd: false)
    }
}
