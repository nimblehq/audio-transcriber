import Foundation
import MeetingTranscriberKit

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
}
