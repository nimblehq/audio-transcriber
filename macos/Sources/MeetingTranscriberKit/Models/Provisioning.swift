import Foundation

/// First-run provisioning status (`GET/POST /api/provisioning*`). Drives the
/// setup wizard: token entry, model-download progress, and the failure/retry +
/// continue-without-diarization contract (plan slice 4, BR-12/13/14).
public struct ProvisioningStatus: Codable, Equatable {
    public let provisioningCompleted: Bool
    public let modelsPresent: Bool
    public let whisperModel: String
    public let diarizationAvailable: Bool
    public let downloadState: DownloadState
    public let downloadProgress: Int
    public let downloadError: String?
    /// Why the download failed (`access` or `other`); nil unless `downloadState == .failed`.
    public let downloadFailure: DownloadFailure?
    /// Guided-setup data from the service's single model declaration (BR-3, plan C-2).
    public let hfSetup: HFSetupGuide?
    /// Last HuggingFace access check for the stored token (plan C-2).
    public let accessCheck: AccessCheck?
    /// True while an access check holds the service's single-flight lock (EC-11).
    public let accessCheckRunning: Bool

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        provisioningCompleted = try c.decode(Bool.self, forKey: .provisioningCompleted)
        modelsPresent = try c.decode(Bool.self, forKey: .modelsPresent)
        whisperModel = try c.decode(String.self, forKey: .whisperModel)
        diarizationAvailable = try c.decode(Bool.self, forKey: .diarizationAvailable)
        downloadState = try c.decodeIfPresent(DownloadState.self, forKey: .downloadState) ?? .idle
        downloadProgress = try c.decodeIfPresent(Int.self, forKey: .downloadProgress) ?? 0
        downloadError = try c.decodeIfPresent(String.self, forKey: .downloadError)
        downloadFailure = try c.decodeIfPresent(DownloadFailure.self, forKey: .downloadFailure)
        hfSetup = try c.decodeIfPresent(HFSetupGuide.self, forKey: .hfSetup)
        accessCheck = try c.decodeIfPresent(AccessCheck.self, forKey: .accessCheck)
        accessCheckRunning = try c.decodeIfPresent(Bool.self, forKey: .accessCheckRunning) ?? false
    }
}

// MARK: - HuggingFace access check (guided-huggingface-setup BR-8..BR-14, plan C-1/C-2)
//
// Facts only: the service never sends user-facing sentences. Copy lives in
// `AccessChecklistPresentation` (plan TD-5). Unknown enum values decode to a safe
// fallback so a newer service never breaks an older app.

public enum DownloadFailure: String, Codable, Equatable {
    case access, other

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DownloadFailure(rawValue: raw) ?? .other
    }
}

/// Status of one checklist line (BR-9).
public enum LineStatus: String, Codable, Equatable {
    case granted, missing, pending
    case notChecked = "not_checked"

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LineStatus(rawValue: raw) ?? .notChecked
    }
}

/// Overall result of an access check (plan Derived Fields).
public enum AccessOutcome: String, Codable, Equatable {
    case allGranted = "all_granted"
    case actionNeeded = "action_needed"
    case noToken = "no_token"
    case invalidToken = "invalid_token"
    case unreachable
    case rateLimited = "rate_limited"
    case error

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = AccessOutcome(rawValue: raw) ?? .error
    }
}

public struct TokenCheck: Codable, Equatable {
    public let status: LineStatus
    public let account: String?
    public let role: String?
    public let canReadGatedRepos: Bool?
}

public struct GatedModel: Codable, Equatable {
    public let repoId: String
    public let displayName: String
    public let pageUrl: String
}

public struct ModelAccess: Codable, Equatable {
    public let repoId: String
    public let displayName: String
    public let pageUrl: String
    public let status: LineStatus
}

/// Result of `POST /api/provisioning/access-check`. Never contains the token.
public struct AccessCheck: Codable, Equatable {
    public let outcome: AccessOutcome
    public let token: TokenCheck
    public let models: [ModelAccess]
    /// Redacted error text; only set for `outcome == .error` (BR-14).
    public let detail: String?
}

public struct HFSetupGuide: Codable, Equatable {
    public let tokenCreateUrl: String
    public let gatedModels: [GatedModel]
}
