import Foundation
import MeetingTranscriberKit

private func present(_ json: String) -> AccessChecklistPresentation {
    AccessChecklistPresentation(result: AccessFixtures.decodeCheck(json), guide: AccessFixtures.guide)
}

private let tokenPage = URL(string: "https://huggingface.co/settings/tokens/new?tokenType=read")

func runAccessChecklistPresentationTests() {
    suite("Checklist: one token line, one line per gated model (BR-9)") {
        let p = AccessChecklistPresentation(result: AccessFixtures.decodeCheck(AccessFixtures.allGranted))
        expectEqual(p.lines.count, 4, "token + three models")
        expectEqual(p.lines[0].id, AccessChecklistPresentation.tokenLineID, "token line first")
        expectEqual(p.lines.map(\.status), [.granted, .granted, .granted, .granted], "all granted")
        expectEqual(p.lines[0].message, "Token for the HuggingFace account jdoe.", "names the account")
        expect(p.lines.dropFirst().allSatisfy { $0.actionURL == nil }, "granted lines offer no fix")
        expectNil(p.detail, "no detail when all granted")
    }

    suite("Checklist: missing model names the fix and its page (BR-10, EC-4)") {
        let p = AccessChecklistPresentation(result: AccessFixtures.decodeCheck(AccessFixtures.twoOfThree))
        let missing = p.lines[2]
        expectEqual(missing.status, .missing, "second model missing")
        expectEqual(missing.statusLabel, "Missing", "label")
        expectEqual(missing.message, "Open this model's page and click Agree.", "fix text")
        expectEqual(missing.actionURL, URL(string: "https://huggingface.co/pyannote/speaker-diarization-3.1"),
                    "opens that model's page")
        expectEqual(missing.actionTitle, "Open model page", "button title")
        expectNil(p.lines[1].actionURL, "granted model has no button")
    }

    suite("Checklist: pending model explains the wait (EC-8)") {
        let json = AccessFixtures.check(outcome: "action_needed", statuses: ["granted", "granted", "pending"])
        let line = AccessChecklistPresentation(result: AccessFixtures.decodeCheck(json)).lines[3]
        expectEqual(line.statusLabel, "Missing", "shown as missing (BR-9)")
        expect(line.message?.contains("approval") == true, "explains the wait")
        expect(line.message?.contains("Check again") == true, "offers Check again")
        expect(line.actionURL != nil, "keeps the page button")
    }

    suite("Checklist: invalid token is a token problem (BR-11)") {
        let p = AccessChecklistPresentation(result: AccessFixtures.decodeCheck(AccessFixtures.invalidToken))
        expectEqual(p.lines[0].status, .missing, "token line missing")
        expect(p.lines[0].message?.contains("not valid") == true, "token-specific message")
        expectEqual(p.lines.dropFirst().map(\.statusLabel), ["Not checked", "Not checked", "Not checked"],
                    "models not checked")
        expect(p.lines.dropFirst().allSatisfy { $0.message == nil && $0.actionURL == nil },
               "no model fix offered")
        expect(p.summary.contains("token"), "summary names the token")
    }

    suite("Checklist: offline and rate limit mark nothing missing (EC-5, EC-6)") {
        for (outcome, phrase) in [("unreachable", "internet"), ("rate_limited", "few minutes")] {
            let json = AccessFixtures.check(outcome: outcome, token: "not_checked", account: nil, role: nil,
                                            statuses: ["not_checked", "not_checked", "not_checked"])
            let p = AccessChecklistPresentation(result: AccessFixtures.decodeCheck(json))
            expect(p.summary.contains(phrase), "\(outcome) summary")
            expect(!p.lines.contains { $0.status == .missing }, "\(outcome): no line missing")
        }
    }

    suite("Checklist: unknown error shows a summary first, detail redacted (BR-14)") {
        let json = AccessFixtures.check(outcome: "error", statuses: ["not_checked", "not_checked", "not_checked"],
                                        detail: "500 Server Error for hf_TESTTOKENabc123")
        let p = AccessChecklistPresentation(result: AccessFixtures.decodeCheck(json))
        expect(p.summary.hasPrefix("Something went wrong"), "plain summary")
        expect(p.detail?.contains("500 Server Error") == true, "keeps the detail")
        expect(p.detail?.contains("TESTTOKEN") == false, "detail redacted")
    }

    suite("Tips: every model missing puts the wrong token type first (#160 AC-1, EC-2)") {
        let p = present(AccessFixtures.allMissing)
        expectEqual(p.tips.map(\.kind), [.wrongTokenType, .differentAccount], "order")
        expect(p.tips[0].message.contains("Read"), "says to create a Read token")
        expectEqual(p.tips[0].actionURL, tokenPage, "opens the token page")
        expect(p.tips[0].actionTitle != nil, "button has a title")

        let withoutGuide = AccessChecklistPresentation(result: AccessFixtures.decodeCheck(AccessFixtures.allMissing))
        expectEqual(withoutGuide.tips.first?.kind, .wrongTokenType, "tip stays without guide data")
        expectNil(withoutGuide.tips.first?.actionURL, "no button without guide data")
        expectNil(withoutGuide.tips.first?.actionTitle, "no button title without guide data")
    }

    suite("Tips: wrong token type stands out for a fine-grained token without gated access (EC-2)") {
        let cases: [(role: String?, canRead: Bool?, emphasized: Bool)] = [
            ("fineGrained", nil, true), ("fineGrained", false, true), ("fineGrained", true, false),
            ("read", nil, false), (nil, nil, false),
        ]
        for c in cases {
            let p = present(AccessFixtures.check(outcome: "action_needed", role: c.role, canRead: c.canRead,
                                                 statuses: ["missing", "missing", "missing"]))
            let label = "role \(c.role ?? "nil"), canRead \(c.canRead.map(String.init) ?? "nil")"
            expectEqual(p.tips.first?.kind, .wrongTokenType, "\(label): first")
            expectEqual(p.tips.first?.emphasized, c.emphasized, "\(label): emphasis")
        }
    }

    suite("Tips: any missing model names the token's account (#160 AC-2, EC-3)") {
        let p = present(AccessFixtures.twoOfThree)
        expectEqual(p.tips.map(\.kind), [.differentAccount], "one missing: no token type tip")
        expect(p.tips[0].message.contains("jdoe"), "names the account")
        expect(p.tips[0].message.contains("same account"), "conditions on the same account")

        let unnamed = present(AccessFixtures.check(outcome: "action_needed", account: nil,
                                                   statuses: ["granted", "missing", "granted"]))
        expectEqual(unnamed.tips.map(\.kind), [.differentAccount], "shown without an account name")
        expect(unnamed.tips[0].message.contains("same account"), "generic wording")

        let mixed = present(AccessFixtures.check(outcome: "action_needed", statuses: ["missing", "missing", "pending"]))
        expectEqual(mixed.tips.map(\.kind), [.differentAccount], "a pending model rules out the token type tip")
    }

    suite("Tips: none when nothing is missing") {
        expect(present(AccessFixtures.allGranted).tips.isEmpty, "all granted")
        expect(present(AccessFixtures.onePending).tips.isEmpty, "only pending")
        expect(present(AccessFixtures.check(outcome: "no_token", token: "not_checked", account: nil, role: nil,
                                            statuses: ["not_checked", "not_checked", "not_checked"])).tips.isEmpty,
               "no token")
    }

    suite("Tips: invalid token covers an incomplete paste and an expired token (#160 AC-3)") {
        let p = present(AccessFixtures.invalidToken)
        expectEqual(p.tips.map(\.kind), [.incompletePaste, .expiredToken], "order")
        expect(p.tips[0].message.contains("hf_"), "says what a token starts with")
        expect(p.tips[1].message.contains("expired") && p.tips[1].message.contains("deleted"), "names both causes")
        expectEqual(p.tips[1].actionURL, tokenPage, "opens the token page")
    }

    suite("Checklist: a run stopped partway marks nothing missing (#160 AC-4, AC-5)") {
        for (outcome, phrase) in [("unreachable", "Can't reach HuggingFace"), ("rate_limited", "few minutes")] {
            let p = present(AccessFixtures.check(outcome: outcome, statuses: ["missing", "pending", "not_checked"]))
            expectEqual(p.lines.dropFirst().map(\.statusLabel), ["Not checked", "Not checked", "Not checked"],
                        "\(outcome): no model missing")
            expect(p.lines.dropFirst().allSatisfy { $0.message == nil && $0.actionURL == nil }, "\(outcome): no fix")
            expect(p.tips.isEmpty, "\(outcome): no tips")
            expect(p.summary.contains(phrase), "\(outcome): summary")
            expect(p.summary.contains("token is saved"), "\(outcome): says the token is kept")

            let granted = present(AccessFixtures.check(outcome: outcome, statuses: ["granted", "missing", "not_checked"]))
            expectEqual(granted.lines[1].status, .granted, "\(outcome): granted line keeps its status")
        }
    }

    suite("Checklist: pending approval can wait (#160 AC-6, EC-8)") {
        let p = present(AccessFixtures.onePending)
        let message = p.lines[3].message ?? ""
        expect(message.contains("take time"), "approval may take time")
        expect(message.contains("Check again"), "offers Check again")
        expect(message.contains("skip"), "can skip and finish later")
        expect(p.summary.contains("approval"), "summary explains the wait")

        let mixed = present(AccessFixtures.check(outcome: "action_needed", statuses: ["granted", "missing", "pending"]))
        expect(mixed.summary.contains("steps are still missing"), "a missing model keeps the fix summary")
    }

    suite("Checklist: no contact or support channel (#160 AC-7, BR-22)") {
        let results = [
            AccessFixtures.allGranted, AccessFixtures.twoOfThree, AccessFixtures.allMissing,
            AccessFixtures.onePending, AccessFixtures.invalidToken, AccessFixtures.unreachable,
            AccessFixtures.check(outcome: "rate_limited", statuses: ["granted", "not_checked", "not_checked"]),
            AccessFixtures.check(outcome: "error", statuses: ["not_checked", "not_checked", "not_checked"]),
            AccessFixtures.check(outcome: "no_token", token: "not_checked", account: nil, role: nil,
                                 statuses: ["not_checked", "not_checked", "not_checked"]),
        ]
        for json in results {
            let p = present(json)
            let text = ([p.summary] + p.lines.compactMap(\.message) + p.tips.flatMap { [$0.title, $0.message] })
                .joined(separator: " ").lowercased()
            for word in ["contact", "support", "email", "maintainer"] {
                expect(!text.contains(word), "no \"\(word)\" in: \(p.summary)")
            }
            let urls = p.lines.compactMap(\.actionURL) + p.tips.compactMap(\.actionURL)
            expect(urls.allSatisfy { $0.scheme == "https" && $0.host == "huggingface.co" }, "only HuggingFace pages")
        }
    }
}
