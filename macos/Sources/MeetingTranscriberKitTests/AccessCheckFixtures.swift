import Foundation
import MeetingTranscriberKit

// Shared HuggingFace access-check JSON fixtures (plan Test Strategy, #158).
// Used by the decoding, presentation and setup-model suites.

enum AccessFixtures {
    static let models: [(repo: String, name: String)] = [
        ("pyannote/segmentation-3.0", "Segmentation 3.0"),
        ("pyannote/speaker-diarization-3.1", "Speaker diarization 3.1"),
        ("pyannote/speaker-diarization-community-1", "Speaker diarization community-1"),
    ]

    /// An `AccessCheck` body. `statuses` gives one status per model, in order.
    static func check(outcome: String, token: String = "granted", account: String? = "jdoe",
                      role: String? = "read", canRead: Bool? = nil,
                      statuses: [String], detail: String? = nil) -> String {
        let lines = zip(models, statuses).map { model, status in
            """
            {"repo_id":"\(model.repo)","display_name":"\(model.name)",
             "page_url":"https://huggingface.co/\(model.repo)","status":"\(status)"}
            """
        }.joined(separator: ",")
        return """
        {"outcome":"\(outcome)",
         "token":{"status":"\(token)","account":\(quoted(account)),"role":\(quoted(role)),
                  "can_read_gated_repos":\(canRead.map(String.init) ?? "null")},
         "models":[\(lines)],"detail":\(quoted(detail)),"checked_at":"2026-12-11T09:00:00Z"}
        """
    }

    static let allGranted = check(outcome: "all_granted", statuses: ["granted", "granted", "granted"])
    static let twoOfThree = check(outcome: "action_needed", statuses: ["granted", "missing", "granted"])
    static let allMissing = check(outcome: "action_needed", statuses: ["missing", "missing", "missing"])
    static let onePending = check(outcome: "action_needed", statuses: ["granted", "granted", "pending"])
    static let unreachable = check(outcome: "unreachable", token: "not_checked", account: nil, role: nil,
                                   statuses: ["not_checked", "not_checked", "not_checked"])
    static let invalidToken = check(outcome: "invalid_token", token: "missing", account: nil, role: nil,
                                    statuses: ["not_checked", "not_checked", "not_checked"])

    static let onlyNewMissing = check(outcome: "action_needed", statuses: ["granted", "granted", "missing"])

    /// A `ProvisioningStatus` body with the C-2 fields. `tokenStored` is what the
    /// service reports as `diarization_available`.
    static func status(state: String = "idle", progress: Int = 0, error: String? = nil,
                       failure: String? = nil, accessCheck: String? = nil, running: Bool = false,
                       completed: Bool = false, tokenStored: Bool = false) -> String {
        let guide = models.map { model in
            #"{"repo_id":"\#(model.repo)","display_name":"\#(model.name)","page_url":"https://huggingface.co/\#(model.repo)"}"#
        }.joined(separator: ",")
        return """
        {"provisioning_completed":\(completed),"models_present":\(completed),"whisper_model":"large-v3",
         "diarization_available":\(tokenStored),"download_state":"\(state)","download_progress":\(progress),
         "download_error":\(quoted(error)),"download_failure":\(quoted(failure)),
         "hf_setup":{"token_create_url":"https://huggingface.co/settings/tokens/new?tokenType=read",
                     "gated_models":[\(guide)]},
         "access_check":\(accessCheck ?? "null"),"access_check_running":\(running)}
        """
    }

    static let guide = decodeStatus(status()).hfSetup

    static func decodeCheck(_ json: String) -> AccessCheck {
        try! JSONCoding.makeDecoder().decode(AccessCheck.self, from: Data(json.utf8))
    }

    static func decodeStatus(_ json: String) -> ProvisioningStatus {
        try! JSONCoding.makeDecoder().decode(ProvisioningStatus.self, from: Data(json.utf8))
    }

    private static func quoted(_ value: String?) -> String {
        value.map { "\"\($0)\"" } ?? "null"
    }
}
