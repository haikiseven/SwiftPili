import SwiftUI
import UIKit

struct HangReportView: View {
    @State private var entries: [HangReportStore.Entry] = []
    @State private var copied = false

    var body: some View {
        Group {
            if entries.isEmpty {
                ContentUnavailableView(
                    "No App Reports",
                    systemImage: "checkmark.shield",
                    description: Text("No hang, crash, or exit reports recorded.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(entries) { entry in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.capturedAt.formatted(date: .abbreviated, time: .standard))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(entry.text)
                                    .font(.system(size: 10, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if entry.id != entries.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(12)
                }
            }
        }
        .navigationTitle(Text("App Reports"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    UIPasteboard.general.string = entries
                        .map { entry in
                            "captured \(entry.capturedAt.formatted(date: .abbreviated, time: .standard))\n\(entry.text)"
                        }
                        .joined(separator: "\n\n----\n\n")
                    copied = true
                } label: {
                    Label {
                        copied ? Text("Copied") : Text("Copy All")
                    } icon: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    }
                }
                .disabled(entries.isEmpty)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    copied = false
                    Task { await reloadEntries() }
                } label: {
                    Label {
                        Text("Refresh")
                    } icon: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
        }
        .task {
            await reloadEntries()
        }
    }

    private func reloadEntries() async {
        let loaded = await Task.detached(priority: .userInitiated) {
            HangReportStore.shared.entries()
        }.value
        guard !Task.isCancelled else { return }
        entries = loaded
    }
}
