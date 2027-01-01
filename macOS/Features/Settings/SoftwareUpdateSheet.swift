import SwiftUI

public struct SoftwareUpdateSheet: View {
    @ObservedObject private var updates = UpdateCheckerService.shared
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Sidebrief \(updates.newRelease?.version ?? "") is available").font(.headline)
            Text("You have \(updates.currentVersion). The download opens in your browser. Then drag the new version to Applications.")
                .foregroundStyle(.quiet)
                .fixedSize(horizontal: false, vertical: true)
            if let notes = updates.newRelease?.body, !notes.isEmpty {
                ScrollView {
                    Text(notes).frame(maxWidth: .infinity, alignment: .leading).padding(12).textSelection(.enabled)
                }
                .frame(height: 180)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
            }
            HStack {
                Spacer()
                Button("Later", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Download") {
                    updates.downloadUpdate()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }
}
