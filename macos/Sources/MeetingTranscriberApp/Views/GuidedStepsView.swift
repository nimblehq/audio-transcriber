import AppKit
import SwiftUI
import MeetingTranscriberKit

/// The guided HuggingFace setup: an intro, then four numbered steps (account,
/// model conditions, create token, paste token). Text and buttons come first;
/// the annotated screenshot sits below them and is hidden when the file is
/// missing, so every step works without it (BR-7, EC-7).
/// Spec: docs/specs/guided-huggingface-setup.md (BR-1..BR-7, BR-15).
/// Plan: docs/plans/guided-huggingface-setup/plan.md (TD-6, TD-7). Copy comes
/// from `GuidedSetupContent`; this view only lays it out.
struct GuidedStepsView: View {
    let content: GuidedSetupContent
    let step: GuidedStep
    @Binding var token: String
    let busy: Bool
    /// "Skip for now" in the wizard, "Cancel" in Settings.
    let exitTitle: String
    let onNext: () -> Void
    let onBack: () -> Void
    let onSubmit: () -> Void
    let onExit: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var copied = false

    var body: some View {
        if step == .intro {
            intro
        } else {
            numberedStep(content.step(step))
        }
    }

    // MARK: Intro

    private var intro: some View {
        let intro = content.step(.intro)
        return VStack(alignment: .leading, spacing: 14) {
            Text(intro.title).font(.title2.weight(.semibold))
            paragraphs(intro)
            HStack {
                exitButton
                Spacer()
                // The guided path is the default action (BR-15).
                Button(GuidedSetupContent.startTitle, action: onNext)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
            .padding(.top, 6)
        }
    }

    // MARK: Numbered steps

    private func numberedStep(_ step: GuidedSetupContent.Step) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                if let number = step.number {
                    Text("Step \(number) of \(GuidedSetupContent.stepCount)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text(step.title).font(.title3.weight(.semibold))
            }
            paragraphs(step)
            if !step.links.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(step.links) { link in
                        Button {
                            openURL(link.url)
                        } label: {
                            Label(link.title, systemImage: "arrow.up.right.square")
                        }
                    }
                }
            }
            if let value = step.copyValue {
                copyRow(value)
            }
            if step.id == .pasteToken {
                SecureField("HuggingFace token", text: $token)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(onSubmit)
            }
            if let name = step.screenshot, let image = Self.screenshot(named: name) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    // Screenshots are 2x: never draw one larger than its native
                    // size, so a narrow crop stays sharp instead of upscaled.
                    .frame(maxWidth: Self.pointWidth(of: image))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                    .accessibilityLabel(step.screenshotCaption ?? step.title)
            }
            footer(step)
                .padding(.top, 6)
        }
    }

    private func copyRow(_ value: String) -> some View {
        HStack(spacing: 10) {
            Text("Token name:").foregroundStyle(.secondary)
            Text(value)
                .font(.body.monospaced())
                .textSelection(.enabled)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                copied = true
            }
            .controlSize(.small)
        }
    }

    private func footer(_ step: GuidedSetupContent.Step) -> some View {
        HStack {
            exitButton
            Spacer()
            Button("Back", action: onBack)
                .disabled(busy)
            if step.id == .pasteToken {
                Button("Continue", action: onSubmit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy || token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                Button("Next", action: onNext)
                    .keyboardShortcut(.defaultAction)
                    .disabled(busy)
            }
        }
    }

    // MARK: Shared pieces

    private func paragraphs(_ step: GuidedSetupContent.Step) -> some View {
        ForEach(step.paragraphs, id: \.self) { paragraph in
            Text(paragraph)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var exitButton: some View {
        Button(exitTitle, action: onExit)
            .disabled(busy)
    }

    /// Native width in points of a 2x screenshot, from its pixel width.
    static func pointWidth(of image: NSImage) -> CGFloat {
        let pixels = image.representations.map(\.pixelsWide).max() ?? 0
        return pixels > 0 ? CGFloat(pixels) / 2 : image.size.width
    }

    /// Annotated screenshot from `Contents/Resources/HFSetup/<name>.png`, copied
    /// there by `scripts/build_app.sh`. Nil when absent (EC-7, dev runs).
    static func screenshot(named name: String) -> NSImage? {
        guard let url = Bundle.main.resourceURL?
            .appendingPathComponent("HFSetup", isDirectory: true)
            .appendingPathComponent("\(name).png") else { return nil }
        return NSImage(contentsOf: url)
    }
}
