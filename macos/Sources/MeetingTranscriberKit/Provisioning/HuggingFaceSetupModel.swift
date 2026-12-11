import Foundation

/// Phases of the shared HuggingFace setup flow.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-8..BR-14).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-6, State Transitions, C-3).
///
/// #158 starts the flow at `enteringToken`; #159 adds the guided step phases
/// before it, and #161 adds the "entry with a stored token" path.
public enum HuggingFaceSetupPhase: Equatable {
    /// Token field (optional; Skip is always available).
    case enteringToken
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
    public static func from(_ status: ProvisioningStatus) -> HuggingFaceSetupPhase {
        if status.provisioningCompleted {
            return .completed(diarizationAvailable: status.diarizationAvailable)
        }
        switch status.downloadState {
        case .downloading:
            return .downloading(progress: status.downloadProgress)
        case .completed:
            return .downloading(progress: 100)
        case .failed:
            if status.downloadFailure == .access, let check = status.accessCheck {
                return .checklist(check)
            }
            return .failed(message: status.downloadError ?? HuggingFaceSetupModel.genericFailure)
        case .idle:
            return .enteringToken
        }
    }
}

/// State machine for the HuggingFace setup flow, shared by the setup wizard and
/// (from #161) Settings. All checks and the download gate run in the service
/// (plan TD-1, TD-4); this type only sequences the calls.
public final class HuggingFaceSetupModel {
    static let genericFailure = "The model download failed. Check your connection and try again."
    static let checkLostFailure = "The access check did not finish. Select Retry to try again."

    public private(set) var phase: HuggingFaceSetupPhase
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
        self.phase = HuggingFaceSetupPhase.from(initial)
        self.pollInterval = pollInterval
        self.maxPolls = maxPolls
    }

    /// Whether "Check again" would start a new check now.
    public var isChecking: Bool {
        lock.withLock { checkInFlight }
    }

    /// Store the trimmed token (EC-1), then check access.
    @discardableResult
    public func submit(token: String) async -> HuggingFaceSetupPhase {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await client.setToken(trimmed)
        } catch {
            phase = .failed(message: Self.message(for: error))
            return phase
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
            phase = HuggingFaceSetupPhase.from(try await client.provisioning())
        } catch {
            phase = .failed(message: Self.message(for: error))
        }
        return phase
    }

    /// Retry the download without changing the token. The service re-checks
    /// access first (TD-4).
    @discardableResult
    public func retry() async -> HuggingFaceSetupPhase {
        await startDownload()
    }

    /// Skip diarization: clear the token and provision Whisper only (BR-17).
    @discardableResult
    public func skip() async -> HuggingFaceSetupPhase {
        do {
            _ = try await client.setToken("")
        } catch {
            phase = .failed(message: Self.message(for: error))
            return phase
        }
        return await startDownload()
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
                phase = .failed(message: Self.checkLostFailure)
                return phase
            }
            result = other
        } catch {
            phase = .failed(message: Self.message(for: error))
            return phase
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
        guard result.outcome == .allGranted else {
            phase = .checklist(result)
            return phase
        }
        return await startDownload()
    }

    private func startDownload() async -> HuggingFaceSetupPhase {
        do {
            let next = HuggingFaceSetupPhase.from(try await client.startModelDownload())
            // The service starts the download thread before it reports state, so
            // a fresh run can still read as idle: show it as starting.
            phase = next == .enteringToken ? .downloading(progress: 0) : next
        } catch {
            phase = .failed(message: Self.message(for: error))
        }
        return phase
    }

    private static func message(for error: Error) -> String {
        (error as? APIError)?.userMessage ?? genericFailure
    }
}
