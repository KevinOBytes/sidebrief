import SwiftUI

/// Shown once: what Sidebrief needs from the user before the first meeting.
struct OnboardingView: View {
    let onDone: () -> Void

    private enum Step: Int, CaseIterable {
        case permissions
        case transcription
        case assistant
    }

    @State private var step = Step.permissions
    @StateObject private var checks = AudioChecks()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
                    .frame(width: 44, height: 44)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.title.bold())
                    Text(explanation).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 4)

            switch step {
            case .permissions: Form { PermissionRows(checks: checks) }.formStyle(.grouped)
            case .transcription: TranscriptionSettings()
            case .assistant: AssistantSettings()
            }

            HStack {
                if let previous = Step(rawValue: step.rawValue - 1) { Button("Back") { step = previous } }
                Spacer()
                Text("Step \(step.rawValue + 1) of \(Step.allCases.count)").foregroundStyle(.quiet)
                Spacer()
                if let next = Step(rawValue: step.rawValue + 1) {
                    Button("Continue") { step = next }.keyboardShortcut(.defaultAction)
                } else {
                    Button("Done", action: onDone).keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
        }
        .frame(width: 600, height: 500)
        .interactiveDismissDisabled()
    }

    private var title: String {
        switch step {
        case .permissions: "Let Sidebrief hear your meetings"
        case .transcription: "Choose who writes down what is said"
        case .assistant: "Choose who helps you answer"
        }
    }

    private var icon: String {
        switch step {
        case .permissions: "waveform"
        case .transcription: "text.quote"
        case .assistant: "sparkles"
        }
    }

    private var explanation: String {
        switch step {
        case .permissions: "Recordings stay on this Mac, encrypted. You can change this later in Settings."
        case .transcription: "Apple's recognition is free and needs no key."
        case .assistant: "You need an API key for suggestions, questions, translation and summaries. Recording and Apple's transcription work without one."
        }
    }
}
