import SwiftUI
import MeetingTranscriberKit

/// The shared HuggingFace setup flow: intro and guided steps (#159), token
/// entry, access check, checklist, then the model download. Hosted by the setup
/// wizard and by Settings (BR-18), which differ only in their exit button. In the
/// wizard, "Skip for now" explains what is lost before it finishes setup
/// (BR-15..BR-17); in Settings, "Cancel" leaves the flow and keeps the token.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-1..BR-20).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-6, State Transitions).
struct HuggingFaceSetupFlow: View {
    enum Exit {
        /// Clear the token and finish setup with transcription only.
        case skip
        /// Leave the flow; the stored token stays as it is.
        case cancel(() -> Void)
    }

    let model: HuggingFaceSetupModel
    let exit: Exit
    let onComplete: () -> Void

    @State private var phase: HuggingFaceSetupPhase
    /// The last checklist shown, kept on screen while "Check again" runs.
    @State private var lastResult: AccessCheck?
    @State private var token = ""
    @State private var busy = false
    @State private var confirmingSkip = false

    init(model: HuggingFaceSetupModel, exit: Exit, onComplete: @escaping () -> Void) {
        self.model = model
        self.exit = exit
        self.onComplete = onComplete
        _phase = State(initialValue: model.phase)
        _lastResult = State(initialValue: model.lastCheck)
    }

    var body: some View {
        content
            .alert(GuidedSetupContent.skipConfirmTitle, isPresented: $confirmingSkip) {
                Button(GuidedSetupContent.skipConfirmAction) { run { await model.skip() } }
                Button("Go back", role: .cancel) {}
            } message: {
                Text(GuidedSetupContent.skipMessage)
            }
            // Entry with a stored token: check it at once (BR-19, BR-20).
            .onAppear { run { await model.open() } }
            .task(id: isDownloading) { await pollWhileDownloading() }
            .onChange(of: phase) { newValue in
                if case let .checklist(result) = newValue { lastResult = result }
                if case .completed = newValue { onComplete() }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case let .step(step):
            GuidedStepsView(
                content: GuidedSetupContent(guide: model.guide),
                step: step,
                token: $token,
                busy: busy,
                exitTitle: exitTitle,
                onNext: { phase = model.next() },
                onBack: { phase = model.back() },
                onSubmit: submit,
                onExit: leave
            )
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
                presentation: AccessChecklistPresentation(result: result, guide: model.guide),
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
                exitButton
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
            Label("Setup could not continue", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange).font(.headline)
            Text(message).foregroundStyle(.secondary)
            HStack {
                exitButton
                Spacer()
                Button("Retry") { run { await model.retry() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        }
    }

    private var exitButton: some View {
        Button(exitTitle, action: leave)
            .disabled(busy)
    }

    private var exitTitle: String {
        switch exit {
        case .skip: return GuidedSetupContent.skipTitle
        case .cancel: return GuidedSetupContent.cancelTitle
        }
    }

    // MARK: Actions

    private var trimmedToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }

    private func leave() {
        switch exit {
        case .skip: confirmingSkip = true
        case let .cancel(onCancel): onCancel()
        }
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
            // Settings can close mid-download: a cancelled poll is not a failure.
            guard !Task.isCancelled else { return }
            phase = await model.refresh()
        }
    }
}
