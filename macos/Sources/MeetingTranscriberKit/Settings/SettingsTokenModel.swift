import Foundation

/// What Settings knows about speaker identification while the setup flow is closed.
public enum DiarizationStatus: Equatable {
    /// No token stored.
    case off
    /// Token and every model granted, and the models are downloaded.
    case on
    /// A token is stored, but a line is missing or the download failed.
    case needsAttention
    /// A token is stored, but the last check could not finish (offline, rate limit).
    case unverified
}

public enum SettingsPhase: Equatable {
    /// Show the status with its actions.
    case idle(DiarizationStatus)
    /// Show the shared setup flow, driven by `SettingsTokenModel.setup`.
    case setup
    /// Removing the token failed; the token is still stored.
    case failed(message: String)
}

/// State for the Settings screen where a user sets up, fixes or removes speaker
/// identification after first-run setup (#104, #161).
///
/// It owns only the idle and remove-token states. The steps, the access check and
/// the download belong to `HuggingFaceSetupModel`, the same one the setup wizard
/// uses.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-18..BR-20, EC-10, EC-12).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-6, State Transitions).
public final class SettingsTokenModel {
    public private(set) var phase: SettingsPhase
    public let setup: HuggingFaceSetupModel
    private var status: DiarizationStatus

    /// With a stored token, opens on the access check; without one, idle.
    public init(setup: HuggingFaceSetupModel) {
        self.setup = setup
        status = setup.tokenStored ? .unverified : .off
        phase = setup.tokenStored ? .setup : .idle(.off)
    }

    /// Walk the guided steps from the start.
    public func beginSetup() {
        setup.reopen(at: .intro)
        phase = .setup
    }

    /// Go straight to the token field; the other steps stay reachable with Back.
    public func changeToken() {
        setup.reopen(at: .pasteToken)
        phase = .setup
    }

    /// Check the stored token and each model again.
    public func checkAccess() {
        setup.reopenForCheck()
        phase = .setup
    }

    /// Leave the flow, after it completed or on Cancel. Never changes the token.
    public func leaveSetup() {
        status = statusAfterSetup()
        phase = .idle(status)
    }

    /// Clear the token. Only diarization needs one, so nothing has to download.
    @discardableResult
    public func removeToken() async -> SettingsPhase {
        if await setup.removeToken() {
            status = .off
            phase = .idle(.off)
        } else {
            phase = .failed(message: "Could not remove the token. Try again.")
        }
        return phase
    }

    /// Back to the status after a failed removal.
    public func dismissFailure() {
        phase = .idle(status)
    }

    // MARK: - Private

    private func statusAfterSetup() -> DiarizationStatus {
        switch setup.phase {
        case .step:
            // The steps change nothing until a token is submitted.
            return status
        case let .checklist(result):
            return Self.status(for: result.outcome)
        case let .completed(diarizationAvailable):
            return diarizationAvailable ? .on : .off
        case .failed:
            return setup.tokenStored ? statusAfterFailure() : .off
        case .checking, .downloading:
            return setup.tokenStored ? .unverified : .off
        }
    }

    private func statusAfterFailure() -> DiarizationStatus {
        switch setup.failedAction {
        case .download: return .needsAttention
        case .check: return .unverified
        // The stored token did not change, so its last check still counts.
        case .saveToken, .skip: return setup.lastCheck.map { Self.status(for: $0.outcome) } ?? status
        }
    }

    private static func status(for outcome: AccessOutcome) -> DiarizationStatus {
        switch outcome {
        case .allGranted: return .on
        case .actionNeeded, .invalidToken: return .needsAttention
        case .unreachable, .rateLimited, .error: return .unverified
        case .noToken: return .off
        }
    }
}
