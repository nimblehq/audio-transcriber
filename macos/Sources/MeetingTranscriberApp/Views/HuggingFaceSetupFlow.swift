import SwiftUI
import MeetingTranscriberKit

/// The shared HuggingFace setup flow: token entry, access check, checklist,
/// then the model download. Hosted by the setup wizard (#158) and, from #161,
/// by Settings. #159 adds the guided steps before the token entry.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-8..BR-17).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-6, State Transitions).
struct HuggingFaceSetupFlow: View {
    let model: HuggingFaceSetupModel
    let onComplete: () -> Void

    @State private var phase: HuggingFaceSetupPhase
    /// The last checklist shown, kept on screen while "Check again" runs.
    @State private var lastResult: AccessCheck?
    @State private var token = ""
    @State private var busy = false

    init(model: HuggingFaceSetupModel, onComplete: @escaping () -> Void) {
        self.model = model
        self.onComplete = onComplete
        _phase = State(initialValue: model.phase)
        if case let .checklist(result) = model.phase {
            _lastResult = State(initialValue: result)
        }
    }

    var body: some View {
        content
            .task(id: isDownloading) { await pollWhileDownloading() }
            .onChange(of: phase) { newValue in
                if case let .checklist(result) = newValue { lastResult = result }
                if case .completed = newValue { onComplete() }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .enteringToken:
            tokenEntry
        case .checking:
            if let lastResult {
                checklist(lastResult, checking: true)
            } else {
                checkingView
            }
        case let .checklist(result):
            checklist(result, checking: busy)
        case let .downloading(progress):
            downloading(progress)
        case let .failed(message):
            failed(message)
        case .completed:
            ProgressView()
        }
    }

    private var tokenEntry: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Paste your HuggingFace token to enable speaker diarization. The app checks your access to each required model before it downloads anything.")
                .foregroundStyle(.secondary)
            SecureField("HuggingFace token", text: $token)
                .textFieldStyle(.roundedBorder)
                .onSubmit { submit() }
            HStack {
                skipButton
                Spacer()
                Button("Continue") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || trimmedToken.isEmpty)
            }
        }
    }

    private var checkingView: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Checking your HuggingFace access…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func checklist(_ result: AccessCheck, checking: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            AccessChecklistView(
                presentation: AccessChecklistPresentation(result: result),
                checking: checking,
                onCheckAgain: checkAgain
            )
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("Use a different token").font(.callout.weight(.medium))
                HStack {
                    SecureField("HuggingFace token", text: $token)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { submit() }
                    Button("Check this token") { submit() }
                        .disabled(checking || trimmedToken.isEmpty)
                }
            }
            HStack {
                skipButton
                Spacer()
            }
        }
    }

    private func downloading(_ progress: Int) -> some View {
        VStack(spacing: 14) {
            Text("Downloading models…").font(.headline)
            ProgressView(value: Double(progress), total: 100)
            Text("\(progress)%").foregroundStyle(.secondary).monospacedDigit()
            Text("This one-time download can take a while.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("The model download failed", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.headline)
            Text(message).foregroundStyle(.secondary)
            HStack {
                skipButton
                Spacer()
                Button("Retry") { run { await model.retry() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        }
    }

    private var skipButton: some View {
        Button("Skip diarization for now") { run { await model.skip() } }
            .disabled(busy)
            .help("Transcribe without separating speakers. You can set this up later in Settings.")
    }

    // MARK: Actions

    private var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }

    private func submit() {
        guard !busy, !trimmedToken.isEmpty else { return }
        let value = token
        token = ""
        // A new token makes the previous checklist stale: show a plain spinner.
        lastResult = nil
        phase = .checking
        run { await model.submit(token: value) }
    }

    private func checkAgain() {
        guard !busy else { return }
        run { await model.checkAgain() }
    }

    private func run(_ action: @escaping () async -> HuggingFaceSetupPhase) {
        busy = true
        Task {
            let next = await action()
            phase = next
            busy = false
        }
    }

    /// While a download runs, poll provisioning until it finishes.
    private func pollWhileDownloading() async {
        while isDownloading && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            phase = await model.refresh()
        }
    }
}
