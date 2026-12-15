import SwiftUI
import MeetingTranscriberKit

/// Native first-run setup (native-macos-app BR-12/13/14). Hosts the shared
/// HuggingFace setup flow: intro, guided steps, access checklist, then the
/// model download. Spec: docs/specs/guided-huggingface-setup.md. Plan:
/// docs/plans/guided-huggingface-setup/plan.md (TD-6).
struct SetupWizardView: View {
    let model: HuggingFaceSetupModel
    let onComplete: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Text("Set up Meeting Transcriber")
                    .font(.title.weight(.semibold))
                HuggingFaceSetupFlow(model: model, exit: .skip, onComplete: onComplete)
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
            .padding(40)
        }
    }
}
