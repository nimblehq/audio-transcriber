import Foundation

/// Phases of the shared HuggingFace setup flow.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-1, BR-8..BR-17).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-6, State Transitions, C-3).
///
/// The flow opens on the intro, then walks the guided steps (#159); the last
/// step holds the token field. With a stored token it opens on the access check
/// instead (#161).
public enum HuggingFaceSetupPhase: Equatable {
    /// A guided step; `.pasteToken` holds the token field. Skip is always available.
    case step(GuidedStep)
    /// An access check is running. "Check again" is ignored meanwhile (EC-11).
    case checking
    /// The check found a gap: show the checklist and "Check again".
    case checklist(AccessCheck)
    case downloading(progress: Int)
    /// A download failure unrelated to access; offers retry or skip.
    case failed(message: String)
    case completed(diarizationAvailable: Bool)

    /// Map a provisioning status to a phase. A download stopped for access
    /// reasons returns to the checklist, never to a raw error (BR-14, BR-19).
    ///
    /// A running or failed download comes before `provisioningCompleted`: the
    /// service keeps that flag once Whisper is in place, so it stays true while
    /// Settings adds the diarization models (EC-12).
    public static func from(_ status: ProvisioningStatus) -> HuggingFaceSetupPhase {
        switch status.downloadState {
        case .downloading:
            return .downloading(progress: status.downloadProgress)
        case .completed, .idle:
            if status.provisioningCompleted {
                return .completed(diarizationAvailable: status.diarizationAvailable)
            }
            // Finished but not flagged yet: the next poll flips to `.completed`.
            return status.downloadState == .completed ? .downloading(progress: 100) : .step(.intro)
        case .failed:
            if status.downloadFailure == .access, let check = status.accessCheck {
                return .checklist(check)
            }
            return .failed(message: status.downloadError ?? HuggingFaceSetupModel.genericFailure)
        }
    }
}

/// The call behind a `failed` phase, so Retry repeats exactly that call.
public enum SetupAction: Equatable {
    case saveToken, skip, check, download
}

/// State machine for the HuggingFace setup flow, shared by the setup wizard and
/// Settings (BR-18). All checks and the download gate run in the service
/// (plan TD-1, TD-4); this type only sequences the calls.
public final class HuggingFaceSetupModel {
    static let genericFailure = "The model download failed. Check your connection and try again."
    static let checkLostFailure = "The access check did not finish. Select Retry to try again."

    public private(set) var phase: HuggingFaceSetupPhase
    /// Gated models and token link for the guided steps (C-2, BR-3).
    public private(set) var guide: HFSetupGuide?
    /// Last check result, kept on screen while a new check runs.
    public private(set) var lastCheck: AccessCheck?
    /// Whether the service holds a HuggingFace token.
    public private(set) var tokenStored: Bool
    /// What failed, while the phase is `failed`.
    public private(set) var failedAction: SetupAction = .download
    /// A token the service has not stored yet, kept so Retry can send it again.
    private var unsavedToken: String?
    /// `open()` still has to check the stored token.
    private var entryCheckPending: Bool
    private let client: APIClient
    private let pollInterval: UInt64
    private let maxPolls: Int
    private let lock = NSLock()
    private var checkInFlight = false

    /// - Parameters:
    ///   - pollInterval: nanoseconds between `GET /api/provisioning` polls while
    ///     another caller's check runs (C-1 returned 409).
    ///   - maxPolls: polls before giving up on that other check.
    public init(client: APIClient, initial: ProvisioningStatus,
                pollInterval: UInt64 = 1_000_000_000, maxPolls: Int = 60) {
        self.client = client
        self.guide = initial.hfSetup
        self.lastCheck = initial.accessCheck
        self.tokenStored = initial.diarizationAvailable
        self.pollInterval = pollInterval
        self.maxPolls = maxPolls
        // Entry with a stored token goes straight to the check, so a user whose
        // access broke sees only what is missing (BR-19, BR-20). A download that
        // is already running keeps its progress.
        entryCheckPending = initial.diarizationAvailable && initial.downloadState != .downloading
        phase = entryCheckPending ? .checking : HuggingFaceSetupPhase.from(initial)
    }

    /// Run the entry check when a token is stored; otherwise do nothing. The
    /// view calls it each time it appears, and the check runs once per entry.
    @discardableResult
    public func open() async -> HuggingFaceSetupPhase {
        guard entryCheckPending else { return phase }
        entryCheckPending = false
        return await runCheck()
    }

    /// Enter the flow again on a guided step (Settings: "Set up", "Change token").
    public func reopen(at step: GuidedStep) {
        guard !isChecking else { return }
        entryCheckPending = false
        unsavedToken = nil
        phase = .step(step)
    }

    /// Enter the flow again on the access check; `open()` then runs it. Ignored
    /// without a stored token.
    public func reopenForCheck() {
        guard tokenStored, !isChecking else { return }
        entryCheckPending = true
        phase = .checking
    }

    /// Whether "Check again" would start a new check now.
    public var isChecking: Bool {
        lock.withLock { checkInFlight }
    }

    /// Move to the next guided step (BR-1). Ignored outside the steps and on the last one.
    @discardableResult
    public func next() -> HuggingFaceSetupPhase {
        if case let .step(current) = phase, let following = current.nextStep {
            phase = .step(following)
        }
        return phase
    }

    /// Move to the previous guided step. Ignored outside the steps and on the intro.
    @discardableResult
    public func back() -> HuggingFaceSetupPhase {
        if case let .step(current) = phase, let previous = current.previousStep {
            phase = .step(previous)
        }
        return phase
    }

    /// Store the trimmed token (EC-1), then check access.
    @discardableResult
    public func submit(token: String) async -> HuggingFaceSetupPhase {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            tokenStored = try await client.setToken(trimmed).diarizationAvailable
            unsavedToken = nil
            lastCheck = nil
        } catch {
            unsavedToken = trimmed
            return fail(.saveToken, Self.message(for: error))
        }
        return await runCheck()
    }

    /// Re-run the checks with the stored token (BR-12). Ignored while a check
    /// runs (EC-11): the call returns the current phase without a request.
    @discardableResult
    public func checkAgain() async -> HuggingFaceSetupPhase {
        await runCheck()
    }

    /// Poll provisioning once; advances `downloading` to completed, failed, or
    /// back to the checklist.
    @discardableResult
    public func refresh() async -> HuggingFaceSetupPhase {
        do {
            apply(try await client.provisioning())
        } catch {
            return fail(.download, Self.message(for: error))
        }
        return phase
    }

    /// Repeat the call that failed. For a download, the service re-checks access
    /// first (TD-4).
    @discardableResult
    public func retry() async -> HuggingFaceSetupPhase {
        switch failedAction {
        case .saveToken: return await submit(token: unsavedToken ?? "")
        case .skip: return await skip()
        case .check: return await runCheck()
        case .download: return await startDownload()
        }
    }

    /// Skip diarization: clear the token and provision Whisper only (BR-17).
    @discardableResult
    public func skip() async -> HuggingFaceSetupPhase {
        do {
            tokenStored = try await client.setToken("").diarizationAvailable
            lastCheck = nil
        } catch {
            return fail(.skip, Self.message(for: error))
        }
        return await startDownload()
    }

    /// Clear the stored token without provisioning anything (Settings: "Remove
    /// token"). False when the service could not be reached.
    public func removeToken() async -> Bool {
        do {
            tokenStored = try await client.setToken("").diarizationAvailable
            lastCheck = nil
            return true
        } catch {
            return false
        }
    }

    // MARK: - Private

    /// Claim the single in-flight check slot; false when a check already runs.
    private func beginCheck() -> Bool {
        lock.withLock {
            if checkInFlight { return false }
            checkInFlight = true
            return true
        }
    }

    private func endCheck() {
        lock.withLock { checkInFlight = false }
    }

    private func runCheck() async -> HuggingFaceSetupPhase {
        guard beginCheck() else { return phase }
        defer { endCheck() }

        phase = .checking
        let result: AccessCheck
        do {
            result = try await client.checkAccess()
        } catch APIError.conflict {
            guard let other = await waitForRunningCheck() else {
                return fail(.check, Self.checkLostFailure)
            }
            result = other
        } catch {
            return fail(.check, Self.message(for: error))
        }
        return await handle(result)
    }

    /// Another caller holds the service's check lock: poll until it finishes,
    /// then use its result (plan State Transitions, `409` row).
    private func waitForRunningCheck() async -> AccessCheck? {
        for _ in 0..<maxPolls {
            try? await Task.sleep(nanoseconds: pollInterval)
            guard let status = try? await client.provisioning() else { continue }
            if !status.accessCheckRunning {
                return status.accessCheck
            }
        }
        return nil
    }

    /// BR-13: start the download only when every line is granted.
    private func handle(_ result: AccessCheck) async -> HuggingFaceSetupPhase {
        lastCheck = result
        guard result.outcome == .allGranted else {
            phase = .checklist(result)
            return phase
        }
        return await startDownload()
    }

    private func startDownload() async -> HuggingFaceSetupPhase {
        do {
            let status = try await client.startModelDownload()
            // The service starts the download thread before it reports state, so
            // a fresh run can still read as idle: show it as starting.
            if status.downloadState == .idle && !status.provisioningCompleted {
                phase = .downloading(progress: 0)
                guide = status.hfSetup ?? guide
            } else {
                apply(status)
            }
        } catch {
            return fail(.download, Self.message(for: error))
        }
        return phase
    }

    private func fail(_ action: SetupAction, _ message: String) -> HuggingFaceSetupPhase {
        failedAction = action
        phase = .failed(message: message)
        return phase
    }

    private func apply(_ status: ProvisioningStatus) {
        phase = HuggingFaceSetupPhase.from(status)
        // A failure the service reports is always the download's.
        failedAction = .download
        guide = status.hfSetup ?? guide
        lastCheck = status.accessCheck ?? lastCheck
    }

    private static func message(for error: Error) -> String {
        (error as? APIError)?.userMessage ?? genericFailure
    }
}
