import SwiftUI
import MeetingTranscriberKit

/// The HuggingFace access checklist: one line for the token and one per gated
/// model, each granted, missing or not checked (a pending gate shows as missing
/// with its own icon and message, EC-8), then the tips that match the result.
/// Spec: docs/specs/guided-huggingface-setup.md (BR-9..BR-12, BR-14, BR-21).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-5, TD-6). Copy comes
/// from `AccessChecklistPresentation`; this view only lays it out.
struct AccessChecklistView: View {
    let presentation: AccessChecklistPresentation
    /// True while a check runs: "Check again" is disabled (EC-11).
    let checking: Bool
    let onCheckAgain: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(presentation.summary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = presentation.detail {
                Text(detail)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(presentation.lines) { line in
                    lineRow(line)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
            ForEach(presentation.tips) { tip in
                tipRow(tip)
            }
            HStack {
                if checking {
                    ProgressView().controlSize(.small)
                    Text("Checking…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Check again", action: onCheckAgain)
                    .disabled(checking)
            }
        }
    }

    private func lineRow(_ line: AccessChecklistPresentation.Line) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon(for: line.status))
                .foregroundStyle(color(for: line.status))
                .accessibilityLabel(line.statusLabel)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(line.title).fontWeight(.medium)
                    Spacer()
                    Text(line.statusLabel).font(.caption).foregroundStyle(color(for: line.status))
                }
                if let message = line.message {
                    // Wrap instead of truncating inside the wizard's ScrollView.
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let url = line.actionURL, let title = line.actionTitle {
                    Button(title) { openURL(url) }
                        .controlSize(.small)
                }
            }
        }
    }

    private func tipRow(_ tip: AccessChecklistPresentation.Tip) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: tip.emphasized ? "lightbulb.fill" : "lightbulb")
                .foregroundStyle(tip.emphasized ? Color.orange : Color.secondary)
                .accessibilityLabel("Tip")
            VStack(alignment: .leading, spacing: 4) {
                Text(tip.title).fontWeight(tip.emphasized ? .semibold : .medium)
                Text(tip.message).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let url = tip.actionURL, let title = tip.actionTitle {
                    Button(title) { openURL(url) }
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(tip.emphasized ? 12 : 0)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(tip.emphasized ? 0.12 : 0)))
    }

    private func icon(for status: LineStatus) -> String {
        switch status {
        case .granted: return "checkmark.circle.fill"
        case .missing: return "xmark.circle.fill"
        case .pending: return "clock.fill"
        case .notChecked: return "minus.circle"
        }
    }

    private func color(for status: LineStatus) -> Color {
        switch status {
        case .granted: return .green
        case .missing: return .red
        case .pending: return .orange
        case .notChecked: return .secondary
        }
    }
}
