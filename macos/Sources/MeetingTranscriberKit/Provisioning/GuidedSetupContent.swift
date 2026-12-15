import Foundation

/// The guided HuggingFace setup steps, in order (BR-1). `intro` is not numbered.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-1..BR-7, BR-15, BR-16).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-2, TD-6, TD-7, C-3).
public enum GuidedStep: Int, CaseIterable, Equatable {
    case intro, account, conditions, createToken, pasteToken

    /// 1-based step number; nil for the intro.
    public var number: Int? { self == .intro ? nil : rawValue }

    public var nextStep: GuidedStep? { GuidedStep(rawValue: rawValue + 1) }
    public var previousStep: GuidedStep? { GuidedStep(rawValue: rawValue - 1) }
}

/// Copy, buttons and screenshot names for each guided step. Model buttons and
/// the token link come from the service's `hf_setup` (BR-3, TD-7), so the steps
/// list exactly the gated models the app downloads. Every step is usable from
/// its text and buttons alone; the screenshot is an aid (EC-7).
public struct GuidedSetupContent {
    public struct Link: Equatable, Identifiable {
        public let title: String
        public let url: URL
        public var id: String { url.absoluteString }
    }

    public struct Step: Equatable, Identifiable {
        public let id: GuidedStep
        public let title: String
        public let paragraphs: [String]
        public let links: [Link]
        /// A value the user copies into a HuggingFace field (the token name, BR-6).
        public let copyValue: String?
        /// Base name of the annotated screenshot in `Contents/Resources/HFSetup/`.
        public let screenshot: String?
        /// Accessibility label and alt text for the screenshot.
        public let screenshotCaption: String?

        public var number: Int? { id.number }
    }

    /// Name the user gives the token on HuggingFace (BR-6). HuggingFace has no
    /// name pre-fill parameter, so the step shows it with a Copy button (TD-7).
    public static let tokenName = "Blah"
    public static let stepCount = GuidedStep.allCases.count - 1

    public static let startTitle = "Set up speaker identification"
    public static let skipTitle = "Skip for now"
    /// Settings replaces "Skip for now" with this: it leaves the flow and keeps
    /// the stored token.
    public static let cancelTitle = "Cancel"
    public static let skipConfirmTitle = "Skip speaker identification?"
    public static let skipMessage = "Without it, everyone in a meeting shows as one speaker. "
        + "You can set it up later in Settings."
    public static let skipConfirmAction = "Finish setup"

    /// Shown in Settings while no token is stored.
    public static let offMessage = "Everyone in a meeting shows as one speaker. "
        + "Set up speaker identification to see who said what."

    static let joinURL = URL(string: "https://huggingface.co/join")!
    static let loginURL = URL(string: "https://huggingface.co/login")!

    private let guide: HFSetupGuide?

    public init(guide: HFSetupGuide?) {
        self.guide = guide
    }

    /// The four numbered steps, in order.
    public var numberedSteps: [Step] {
        GuidedStep.allCases.filter { $0 != .intro }.map(step)
    }

    public func step(_ id: GuidedStep) -> Step {
        switch id {
        case .intro: return intro
        case .account: return account
        case .conditions: return conditions
        case .createToken: return createToken
        case .pasteToken: return pasteToken
        }
    }

    // MARK: - Steps

    private var intro: Step {
        Step(
            id: .intro,
            title: "Know who said what",
            paragraphs: [
                "Speaker identification labels each speaker in your transcripts, "
                    + "so you can see who said what.",
                "It uses models hosted on HuggingFace. Setup takes about five minutes "
                    + "with a free HuggingFace account.",
            ],
            links: [], copyValue: nil, screenshot: nil, screenshotCaption: nil
        )
    }

    private var account: Step {
        Step(
            id: .account,
            title: "Create or sign in to a HuggingFace account",
            paragraphs: [
                "Open HuggingFace and create a free account, or sign in if you already have one.",
                "Use the same account for every step that follows.",
            ],
            links: [
                Link(title: "Create an account", url: Self.joinURL),
                Link(title: "Sign in", url: Self.loginURL),
            ],
            copyValue: nil,
            screenshot: "hf-account",
            screenshotCaption: "The HuggingFace sign-up page, with the email field and the Next button marked."
        )
    }

    private var conditions: Step {
        let models = guide?.gatedModels ?? []
        let target = models.isEmpty ? "each required model's page" : "each of these \(models.count) models"
        return Step(
            id: .conditions,
            title: "Accept each model's conditions",
            paragraphs: [
                "Open \(target) and fill in the short form at the top of the page. "
                    + "It asks for your company or university and your website or use case. "
                    + "Then click Agree. Approval is instant.",
                "Accepting shares your HuggingFace username and email with the model's authors.",
            ],
            links: models.compactMap { model in
                URL(string: model.pageUrl).map { Link(title: model.displayName, url: $0) }
            },
            copyValue: nil,
            screenshot: "hf-conditions",
            screenshotCaption: "A model page with the access form, its fields and the Agree button marked."
        )
    }

    private var createToken: Step {
        Step(
            id: .createToken,
            title: "Create a token",
            paragraphs: [
                "Open the token page. The token type is already set to Read: keep it.",
                "Paste the name below into the name field, then click Create token "
                    + "and copy the token HuggingFace shows you.",
            ],
            links: guide.flatMap { URL(string: $0.tokenCreateUrl) }
                .map { [Link(title: "Open the token page", url: $0)] } ?? [],
            copyValue: Self.tokenName,
            screenshot: "hf-token",
            screenshotCaption: "The new token page, with the Read tab, the name field "
                + "and the Create token button marked."
        )
    }

    private var pasteToken: Step {
        Step(
            id: .pasteToken,
            title: "Paste your token",
            paragraphs: [
                "Copy the token from HuggingFace and paste it below. "
                    + "The app then checks your token and your access to each model "
                    + "before it downloads anything.",
            ],
            links: [], copyValue: nil,
            screenshot: "hf-paste",
            screenshotCaption: "The new token dialog on HuggingFace, with the Copy button marked."
        )
    }
}
