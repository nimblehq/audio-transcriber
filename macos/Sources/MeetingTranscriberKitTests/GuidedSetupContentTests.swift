import Foundation
import MeetingTranscriberKit

// Guided HuggingFace setup steps (#159).
// Spec: docs/specs/guided-huggingface-setup.md (BR-1..BR-7, BR-15, BR-16, EC-7).

private func makeContent() -> GuidedSetupContent {
    GuidedSetupContent(guide: AccessFixtures.decodeStatus(AccessFixtures.status()).hfSetup)
}

private func text(_ step: GuidedSetupContent.Step) -> String {
    step.paragraphs.joined(separator: " ")
}

func runGuidedSetupContentTests() {
    suite("Guided steps: intro explains diarization, time and a free account (AC-1)") {
        let intro = makeContent().step(.intro)
        expectNil(intro.number, "intro is not numbered")
        let body = text(intro)
        expect(body.contains("speaker"), "says what diarization gives")
        expect(body.contains("five minutes"), "says it takes about five minutes")
        expect(body.contains("free HuggingFace account"), "says the account is free")
        expectEqual(GuidedSetupContent.startTitle, "Set up speaker identification", "guided path label")
    }

    suite("Guided steps: account, conditions, token, paste, numbered 1 to 4 (BR-1)") {
        let steps = makeContent().numberedSteps
        expectEqual(steps.map(\.id), [.account, .conditions, .createToken, .pasteToken], "order")
        expectEqual(steps.map(\.number), [1, 2, 3, 4], "numbers")
        expectEqual(GuidedStep.allCases, [.intro, .account, .conditions, .createToken, .pasteToken],
                    "intro comes first")
        expectEqual(GuidedSetupContent.stepCount, 4, "four numbered steps")
    }

    suite("Guided steps: account step links to sign-up and sign-in") {
        let links = makeContent().step(.account).links
        expectEqual(links.map(\.url.absoluteString),
                    ["https://huggingface.co/join", "https://huggingface.co/login"], "account pages")
    }

    suite("Guided steps: conditions step lists every gated model with its page (BR-2, BR-3)") {
        let links = makeContent().step(.conditions).links
        expectEqual(links.map(\.title), AccessFixtures.models.map(\.name), "one button per model, in order")
        expectEqual(links.map(\.url.absoluteString),
                    AccessFixtures.models.map { "https://huggingface.co/\($0.repo)" }, "each opens its page")
    }

    suite("Guided steps: conditions step states the form, instant approval and data shared (BR-4, BR-5)") {
        let body = text(makeContent().step(.conditions))
        expect(body.contains("company or university"), "names the company field")
        expect(body.contains("website or use case"), "names the website field")
        expect(body.contains("instant"), "approval is instant")
        expect(body.contains("username and email"), "says what is shared")
        expect(body.contains("authors"), "says who it is shared with")
    }

    suite("Guided steps: token step opens the Read token page and gives a name (BR-6, TD-7)") {
        let content = makeContent()
        let token = content.step(.createToken)
        expectEqual(token.links.map(\.url.absoluteString),
                    ["https://huggingface.co/settings/tokens/new?tokenType=read"], "pre-filled Read page")
        expectEqual(token.copyValue, "Blah", "name to copy")
        expect(text(token).contains("Read"), "tells the user to keep Read")
    }

    suite("Guided steps: every step has a screenshot and works from text alone (BR-7, EC-7)") {
        let steps = makeContent().numberedSteps
        expectEqual(steps.map(\.screenshot), ["hf-account", "hf-conditions", "hf-token", "hf-paste"],
                    "one screenshot per step")
        expect(steps.allSatisfy { !$0.paragraphs.isEmpty }, "every step has text")
        expect(steps.filter { $0.id != .pasteToken }.allSatisfy { !$0.links.isEmpty },
               "every HuggingFace step has a button")
        expect(steps.allSatisfy { $0.screenshotCaption != nil }, "every screenshot has a caption")
    }

    suite("Guided steps: skip explains what is lost and where to come back (BR-16)") {
        let notice = GuidedSetupContent.skipMessage
        expect(notice.contains("one speaker"), "all speakers show as one")
        expect(notice.contains("Settings"), "set up later in Settings")
        expectEqual(GuidedSetupContent.skipTitle, "Skip for now", "skip label")
    }

    suite("Guided steps: no guide data keeps the steps readable") {
        let content = GuidedSetupContent(guide: nil)
        expect(content.step(.conditions).links.isEmpty, "no model buttons without data")
        expect(!content.step(.conditions).paragraphs.isEmpty, "text still shown")
        expect(text(content.step(.conditions)).hasPrefix("Open each required model's page and"),
               "conditions text reads without a model count")
        expect(content.step(.createToken).links.isEmpty, "no token link without data")
    }
}
