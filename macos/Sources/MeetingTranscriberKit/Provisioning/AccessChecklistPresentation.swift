import Foundation

/// Turns an `AccessCheck` into checklist lines, troubleshooting tips and copy.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-9..BR-11, BR-14, BR-21, BR-22,
/// EC-2, EC-3, EC-5, EC-6, EC-8).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-5: the service returns
/// facts; Kit owns wording, tips and their order).
public struct AccessChecklistPresentation: Equatable {
    public struct Line: Equatable, Identifiable {
        public let id: String
        public let title: String
        public let status: LineStatus
        /// What the user should do, when there is something to do.
        public let message: String?
        /// The page that fixes this line (a model's HuggingFace page).
        public let actionURL: URL?
        public let actionTitle: String?

        public var statusLabel: String { AccessChecklistPresentation.label(for: status) }
    }

    /// A known cause for the failed check, with its fix (BR-21).
    public struct Tip: Equatable, Identifiable {
        public enum Kind: Equatable {
            case wrongTokenType, differentAccount, incompletePaste, expiredToken
        }

        public let kind: Kind
        public let title: String
        public let message: String
        /// The facts point at this cause, so the tip stands out (EC-2).
        public let emphasized: Bool
        public let actionURL: URL?
        public let actionTitle: String?

        public var id: Kind { kind }
    }

    /// Plain-language summary, always shown first (BR-14).
    public let summary: String
    /// Redacted error detail for an unrecognized error, shown under the summary.
    public let detail: String?
    /// One line for the token, then one per gated model (BR-9).
    public let lines: [Line]
    /// Only the tips that match this result, most likely cause first (BR-21).
    public let tips: [Tip]

    public static let tokenLineID = "token"
    static let missingModelMessage = "Open this model's page and click Agree."
    static let pendingModelMessage =
        "Your access request is waiting for the model authors' approval. This can take time. "
        + "Select Check again later. You can skip this for now and finish it in Settings."
    static let openModelPageTitle = "Open model page"
    static let createTokenTitle = "Create a Read token"

    /// - Parameter guide: source of the token page link (plan TD-7). Without it
    ///   the tips keep their text and lose their button.
    public init(result: AccessCheck, guide: HFSetupGuide? = nil) {
        let models = Self.shownModels(result)
        let tokenPage = guide.flatMap { URL(string: $0.tokenCreateUrl) }
        summary = Self.summary(for: result.outcome, models: models)
        detail = result.outcome == .error
            ? result.detail.map(SecretRedaction.redact).flatMap { $0.isEmpty ? nil : $0 }
            : nil
        lines = [Self.tokenLine(result)] + models.map(Self.modelLine)
        tips = Self.tips(for: result, models: models, tokenPage: tokenPage)
    }

    public static func label(for status: LineStatus) -> String {
        switch status {
        case .granted: return "Granted"
        case .missing: return "Missing"
        // BR-9 has three states; EC-8 shows a pending gate as a missing line
        // whose message explains the wait.
        case .pending: return "Missing"
        case .notChecked: return "Not checked"
        }
    }

    /// The model lines to show. A run that stops on a network problem or a rate
    /// limit can already hold a missing or pending model; those lines show as not
    /// checked, because such a run never marks a model as missing (EC-5, EC-6).
    private static func shownModels(_ result: AccessCheck) -> [ModelAccess] {
        guard result.outcome == .unreachable || result.outcome == .rateLimited else { return result.models }
        return result.models.map { $0.status == .granted ? $0 : $0.with(status: .notChecked) }
    }

    private static func summary(for outcome: AccessOutcome, models: [ModelAccess]) -> String {
        switch outcome {
        case .allGranted:
            return "Everything is in place. The model download can start."
        case .actionNeeded where !models.contains { $0.status == .missing }:
            return "You have done your part. The model authors still need to give their approval."
        case .actionNeeded:
            return "Some steps are still missing. Fix the lines below, then select Check again."
        case .invalidToken:
            return "HuggingFace did not accept this token. Fix the token first: the models can't be checked until then."
        case .noToken:
            return "Paste a HuggingFace token to check your access."
        case .unreachable:
            return "Can't reach HuggingFace. Check your internet connection, then select Check again. "
                + "Your token is saved."
        case .rateLimited:
            return "HuggingFace is limiting requests right now. Try again in a few minutes. "
                + "Your token is saved."
        case .error:
            return "Something went wrong while checking your access. Select Check again."
        }
    }

    private static func tokenLine(_ result: AccessCheck) -> Line {
        let message: String?
        switch result.token.status {
        case .granted:
            message = result.token.account.map { "Token for the HuggingFace account \($0)." }
        case .missing:
            message = "This token is not valid."
        case .pending, .notChecked:
            message = nil
        }
        return Line(id: tokenLineID, title: "HuggingFace token", status: result.token.status,
                    message: message, actionURL: nil, actionTitle: nil)
    }

    private static func tips(for result: AccessCheck, models: [ModelAccess], tokenPage: URL?) -> [Tip] {
        if result.outcome == .invalidToken {
            return [incompletePasteTip, expiredTokenTip(tokenPage)]
        }
        let missing = models.filter { $0.status == .missing }
        guard !missing.isEmpty else { return [] }
        var tips: [Tip] = []
        if result.token.status == .granted && missing.count == models.count {
            tips.append(wrongTokenTypeTip(result.token, tokenPage))
        }
        tips.append(differentAccountTip(result.token.account))
        return tips
    }

    private static func wrongTokenTypeTip(_ token: TokenCheck, _ tokenPage: URL?) -> Tip {
        let fineGrained = token.role == "fineGrained" && token.canReadGatedRepos != true
        let cause = fineGrained
            ? "This is a fine-grained token, and it may not be allowed to open these models."
            : "Your token works, but it can't open any of the models. It may be the wrong type."
        return Tip(kind: .wrongTokenType, title: "Wrong token type",
                   message: cause + " On the HuggingFace token page, choose the Read type, "
                       + "create a new token and paste it below.",
                   emphasized: fineGrained,
                   actionURL: tokenPage, actionTitle: tokenPage.map { _ in createTokenTitle })
    }

    private static func differentAccountTip(_ account: String?) -> Tip {
        let owner = account.map { "This token belongs to the HuggingFace account \($0)." }
            ?? "This token belongs to one HuggingFace account."
        return Tip(kind: .differentAccount, title: "Different account",
                   message: owner + " Accept each model's conditions while signed in to that same account.",
                   emphasized: false, actionURL: nil, actionTitle: nil)
    }

    private static let incompletePasteTip = Tip(
        kind: .incompletePaste, title: "Incomplete paste",
        message: "Part of the token may be missing. A token starts with hf_. "
            + "Copy the whole token with the copy button on HuggingFace and paste it below.",
        emphasized: false, actionURL: nil, actionTitle: nil
    )

    private static func expiredTokenTip(_ tokenPage: URL?) -> Tip {
        Tip(kind: .expiredToken, title: "Expired or deleted token",
            message: "The token may have expired or been deleted on HuggingFace. Create a new Read token and paste it below.",
            emphasized: false, actionURL: tokenPage, actionTitle: tokenPage.map { _ in createTokenTitle })
    }

    private static func modelLine(_ model: ModelAccess) -> Line {
        let message: String?
        let hasAction: Bool
        switch model.status {
        case .missing:
            message = missingModelMessage
            hasAction = true
        case .pending:
            message = pendingModelMessage
            hasAction = true
        case .granted, .notChecked:
            message = nil
            hasAction = false
        }
        return Line(id: model.repoId, title: model.displayName, status: model.status, message: message,
                    actionURL: hasAction ? URL(string: model.pageUrl) : nil,
                    actionTitle: hasAction ? openModelPageTitle : nil)
    }
}

private extension ModelAccess {
    func with(status: LineStatus) -> ModelAccess {
        ModelAccess(repoId: repoId, displayName: displayName, pageUrl: pageUrl, status: status)
    }
}
