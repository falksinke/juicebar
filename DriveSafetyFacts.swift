import SwiftUI

struct DriveSafetyFacts: View {
    @ObservedObject var warnings: DriveWarnings

    var body: some View {
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let facts = warnings.safetyFacts(at: Date())
            HStack(alignment: .top, spacing: 8) {
                fact("Waiting to upload", facts.waiting, Explain.waitingToUpload)
                fact("Metadata backup", facts.backup, Explain.metadataBackup)
            }
        }
    }

    private func fact(_ label: String, _ value: String, _ info: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(label).foregroundStyle(.secondary)
                InfoButton(text: info, title: label)
            }
            Text(value).monospacedDigit()
        }
        .font(.system(size: 11))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
