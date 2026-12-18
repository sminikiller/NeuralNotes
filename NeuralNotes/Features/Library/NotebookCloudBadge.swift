import SwiftUI
import NeuralNotesCore

/// Resolve once per visible notebook so the caption and VoiceOver announce
/// the same status, even while the backup queue is changing.
@MainActor
struct NotebookCloudBadge: View {
    let title: String
    let icon: String
    var conflict = false

    static func current(for documentID: UUID) -> Self {
        let cloud = CloudBackupService.shared
        let iCloud = CloudNotebookSync.shared
        let job = cloud.queue.jobs.first { $0.documentID == documentID }
        if cloud.conflicts[documentID] != nil || iCloud.conflicts[documentID] != nil || job?.conflict == true {
            return Self(title: "Conflitto · versioni conservate", icon: "exclamationmark.icloud", conflict: true)
        }
        if job != nil { return Self(title: "In coda", icon: "arrow.clockwise.icloud") }
        if let date = iCloud.syncedDates[documentID] {
            return Self(title: "iCloud · " + date.formatted(date: .numeric, time: .omitted), icon: "checkmark.icloud")
        }
        if let document = cloud.documents.first(where: { $0.id == documentID }) {
            let date = document.updatedAt.map { " · " + $0.formatted(date: .numeric, time: .omitted) } ?? ""
            return Self(title: "Nel cloud" + date, icon: "checkmark.icloud")
        }
        if cloud.accountConnected, !cloud.indexLoaded {
            return Self(title: "Stato cloud da verificare", icon: "questionmark.circle")
        }
        return Self(title: "Solo sull’iPad", icon: "internaldrive")
    }

    func withModificationDate(_ updatedAt: Date) -> some View {
        let date = Text(updatedAt.formatted(date: .abbreviated, time: .omitted))
            .font(.caption).foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 12) { date; self }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 5) { date; self }
        }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: icon)
                .foregroundStyle(conflict ? Color.orange : Color.secondary)
                .accessibilityHidden(true)
            Text(title)
                .foregroundStyle(conflict ? Color.primary : Color.secondary)
                .fontWeight(conflict ? .semibold : .regular)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .multilineTextAlignment(.leading)
    }
}
