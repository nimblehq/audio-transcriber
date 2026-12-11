import Foundation

/// Turns an `AccessCheck` into checklist lines and copy.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-9, BR-10, BR-11, BR-14, EC-5, EC-6, EC-8).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-5: the service returns
/// facts; Kit owns wording). #160 adds the ordered troubleshooting tips here.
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

    /// Plain-language summary, always shown first (BR-14).
    public let summary: String
    /// Redacted error detail for an unrecognized error, shown under the summary.
    public let detail: String?
    /// One line for the token, then one per gated model (BR-9).
    public let lines: [Line]

    public static let tokenLineID = "token"
    static let missingModelMessage = "Open this model's page and click Agree."
    static let pendingModelMessage =
        "Your access request is waiting for the model authors' approval. This can take time. Select Check again later."
    static let openModelPageTitle = "Open model page"

    public init(result: AccessCheck) {
        summary = Self.summary(for: result.outcome)
        detail = result.outcome == .error
            ? result.detail.map(SecretRedaction.redact).flatMap { $0.isEmpty ? nil : $0 }
            : nil
        lines = [Self.tokenLine(result)] + result.models.map(Self.modelLine)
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

    static func summary(for outcome: AccessOutcome) -> String {
        switch outcome {
        case .allGranted:
            return "Everything is in place. The model download can start."
        case .actionNeeded:
            return "Some steps are still missing. Fix the lines below, then select Check again."
        case .invalidToken:
            return "HuggingFace did not accept this token. Fix the token first: the models can't be checked until then."
        case .noToken:
            return "Paste a HuggingFace token to check your access."
        case .unreachable:
            return "Can't reach HuggingFace. Check your internet connection, then select Check again."
        case .rateLimited:
            return "HuggingFace is limiting requests right now. Try again in a few minutes."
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
            message = "This token is not valid. Copy it again from your HuggingFace settings, or create a new one, and paste it here."
        case .pending, .notChecked:
            message = nil
        }
        return Line(id: tokenLineID, title: "HuggingFace token", status: result.token.status,
                    message: message, actionURL: nil, actionTitle: nil)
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
