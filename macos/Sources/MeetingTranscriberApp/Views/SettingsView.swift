import SwiftUI
import MeetingTranscriberKit

/// The app's Settings window (⌘,), reachable any time after first-run (#104).
/// Lets the user see whether speaker identification works, and set it up, fix it
/// or turn it off with the same steps and checklist as the setup wizard (#161).
/// Spec: docs/specs/guided-huggingface-setup.md (BR-18..BR-20).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-6, TD-8).
struct SettingsView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        Group {
            if let client = appState.client {
                // Keyed on client identity so the form reloads if the service
                // restarts with a fresh client.
                TokenSettingsForm(client: client)
                    .id(ObjectIdentifier(client))
            } else {
                notReady
            }
        }
        .frame(width: 540)
        .padding(24)
    }

    private var notReady: some View {
        VStack(spacing: 10) {
            Image(systemName: "gearshape").font(.system(size: 32)).foregroundStyle(.secondary)
            Text("Settings will be available once the transcription service is ready.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
    }
}

/// Settings presented as a sheet from an in-app control (the sidebar gear), as
/// opposed to the standard ⌘, `Settings` scene. Reuses the same form; the
/// caller only reaches this once the service is ready, so the client is passed
/// directly. Chrome adds a title and a Done button.
struct SettingsSheet: View {
    let client: APIClient
    let onDone: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Settings").font(.title2.weight(.semibold))
                Spacer()
                // Esc, not Return: Return belongs to the flow's Next and Continue.
                Button("Done", action: onDone).keyboardShortcut(.cancelAction)
            }
            Divider()
            TokenSettingsForm(client: client)
        }
        .frame(width: 540)
        .padding(24)
    }
}

/// Speaker identification settings, active once the service is ready: the current
/// status, or the same setup flow as the wizard (BR-18). State lives in
/// `SettingsTokenModel` and `HuggingFaceSetupModel`; this view only lays it out.
private struct TokenSettingsForm: View {
    let client: APIClient

    @State private var model: SettingsTokenModel?
    @State private var phase: SettingsPhase?
    @State private var busy = false
    @State private var loadError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Speaker identification").font(.title3.weight(.semibold))
            content
        }
        .task { await load() }
    }

    @ViewBuilder
    private var content: some View {
        if let loadError {
            failed(loadError) {
                Button("Retry") { Task { await load() } }.keyboardShortcut(.defaultAction)
            }
        } else if let model, let phase {
            switch phase {
            case let .idle(status):
                idle(status, model: model)
            case .setup:
                // The steps hold tall screenshots, so the flow scrolls.
                ScrollView {
                    HuggingFaceSetupFlow(
                        model: model.setup,
                        exit: .cancel { update { $0.leaveSetup() } },
                        onComplete: { update { $0.leaveSetup() } }
                    )
                    .id(ObjectIdentifier(model))
                    .padding(.trailing, 12)
                }
                .frame(height: 440)
            case let .failed(message):
                failed(message) {
                    Button("Back") { update { $0.dismissFailure() } }.disabled(busy)
                    Button("Try again", action: remove).keyboardShortcut(.defaultAction).disabled(busy)
                }
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading…").foregroundStyle(.secondary)
            }
        }
    }

    private func idle(_ status: DiarizationStatus, model: SettingsTokenModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            statusLabel(status).font(.headline)
            Text(statusMessage(status))
                .foregroundStyle(.secondary).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if status == .off {
                    Button(GuidedSetupContent.startTitle) { update { $0.beginSetup() } }
                } else {
                    Button("Check access") { update { $0.checkAccess() } }
                    Button("Change token…") { update { $0.changeToken() } }
                    Button("Remove token", role: .destructive, action: remove)
                }
            }
            .disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func statusLabel(_ status: DiarizationStatus) -> some View {
        switch status {
        case .on:
            Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .off:
            Label("Off", systemImage: "person.crop.circle.badge.xmark").foregroundStyle(.secondary)
        case .needsAttention:
            Label("Setup is not finished", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .unverified:
            Label("Access not checked", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }

    private func statusMessage(_ status: DiarizationStatus) -> String {
        switch status {
        case .on:
            return "Your HuggingFace token works and you have access to every required model. "
                + "New meetings show who said what."
        case .off:
            return GuidedSetupContent.offMessage
        case .needsAttention:
            return "Your HuggingFace token is saved, but something is still missing. "
                + "Select Check access to see what to fix."
        case .unverified:
            return "Your HuggingFace token is saved, but the app could not check your access. "
                + "Select Check access to try again."
        }
    }

    private func failed<Actions: View>(_ message: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Something went wrong", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.headline)
            Text(message).foregroundStyle(.secondary).font(.callout)
            HStack {
                Spacer()
                actions()
            }
        }
    }

    // MARK: Actions

    private func load() async {
        loadError = nil
        do {
            let status = try await client.provisioning()
            let created = SettingsTokenModel(setup: HuggingFaceSetupModel(client: client, initial: status))
            model = created
            phase = created.phase
        } catch {
            loadError = (error as? APIError)?.userMessage ?? "Could not load settings."
        }
    }

    private func update(_ change: (SettingsTokenModel) -> Void) {
        guard let model else { return }
        change(model)
        phase = model.phase
    }

    private func remove() {
        guard let model, !busy else { return }
        busy = true
        Task {
            phase = await model.removeToken()
            busy = false
        }
    }
}
