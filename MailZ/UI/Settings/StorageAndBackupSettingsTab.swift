import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct StorageAndBackupSettingsTab: View {
    @Environment(AppEnvironment.self) private var env

    @State private var summary: StorageUsageSummary?
    @State private var isBusy: Bool = false
    @State private var statusMessage: String?
    @State private var isErrorStatus: Bool = false
    @State private var showClearAllCacheConfirm: Bool = false

    var body: some View {
        Form {
            Section("Active Storage Overview") {
                LabeledContent("Active Database Profile") {
                    Text(env.activeDatabaseFilename)
                        .font(.body.monospaced())
                }

                if let summary {
                    LabeledContent("SQLite Database Size") {
                        Text(ByteCountFormatter.string(fromByteCount: summary.databaseBytes, countStyle: .file))
                            .font(.body.monospacedDigit())
                    }
                    LabeledContent("WAL Journal Size") {
                        Text(ByteCountFormatter.string(fromByteCount: summary.walBytes, countStyle: .file))
                            .font(.body.monospacedDigit())
                    }
                    LabeledContent("Attachments Folder Size") {
                        Text("\(ByteCountFormatter.string(fromByteCount: summary.attachmentsBytes, countStyle: .file)) (\(summary.downloadedAttachmentCount) files)")
                            .font(.body.monospacedDigit())
                    }
                    LabeledContent("Unindexed Searchable Attachments") {
                        Text("\(summary.unindexedAttachmentCount)")
                            .font(.body.monospacedDigit())
                    }
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Calculating storage usage...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        Task { await refreshSummary() }
                    } label: {
                        Label("Refresh Stats", systemImage: "arrow.clockwise")
                    }
                    .disabled(isBusy)

                    Button {
                        if let url = env.databaseManager.databaseURL?.deletingLastPathComponent() {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    } label: {
                        Label("Reveal in Finder", systemImage: "folder")
                    }
                }
            }

            if let summary, !summary.accountStats.isEmpty {
                Section("Attachments by Account") {
                    ForEach(summary.accountStats) { stat in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stat.displayName)
                                    .font(.subheadline.weight(.medium))
                                Text(stat.emailAddress)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(ByteCountFormatter.string(fromByteCount: stat.totalBytes, countStyle: .file))
                                    .font(.subheadline.monospacedDigit())
                                Text("\(stat.downloadedCount) downloaded")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section("Database & Search Index Maintenance") {
                HStack(spacing: 10) {
                    Button {
                        Task { await compactDatabase() }
                    } label: {
                        Label("Compact Database (VACUUM)", systemImage: "arrow.triangle.2.circlepath.circle")
                    }
                    .disabled(isBusy)

                    Button {
                        Task { await reindexAttachments() }
                    } label: {
                        Label("Reindex Attachments", systemImage: "doc.text.magnifyingglass")
                    }
                    .disabled(isBusy)

                    if isBusy {
                        ProgressView().controlSize(.small)
                    }
                }

                Text("Compacting truncates the WAL journal and reclaims free SQLite pages. Reindexing extracts searchable text (PDF, TXT, LOG, CSV, JSON) for existing downloaded attachments.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("IMAP Attachment Cache") {
                HStack(spacing: 10) {
                    Button {
                        Task { await clearCache(olderThanDays: 30) }
                    } label: {
                        Label("Clear IMAP Cache (30+ Days)", systemImage: "trash")
                    }
                    .disabled(isBusy)

                    Button(role: .destructive) {
                        showClearAllCacheConfirm = true
                    } label: {
                        Label("Clear All IMAP Cache", systemImage: "trash.fill")
                    }
                    .disabled(isBusy)
                }

                Text("Clears only locally cached IMAP attachment files (they remain on your IMAP server and re-download automatically on demand). POP3 attachments are preserved.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Full Backup & Restore") {
                HStack(spacing: 10) {
                    Button {
                        exportBackup()
                    } label: {
                        Label("Export Full Backup (.zip)", systemImage: "externaldrive.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isBusy)

                    Button {
                        restoreBackup()
                    } label: {
                        Label("Restore Backup (.zip)...", systemImage: "arrow.counterclockwise.circle")
                    }
                    .disabled(isBusy)
                }

                Text("Exports a consistent SQLite database snapshot alongside the Attachments folder into a single .zip archive. Account passwords remain safely stored in macOS Keychain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(isErrorStatus ? Color.red : Color.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            "Clear All Cached IMAP Attachments?",
            isPresented: $showClearAllCacheConfirm,
            titleVisibility: .visible
        ) {
            Button("Clear All IMAP Cache", role: .destructive) {
                Task { await clearCache(olderThanDays: nil) }
            }
            Button("action.cancel", role: .cancel) {}
        } message: {
            Text("Local files for IMAP attachments will be removed to free disk space. You can re-download any attachment whenever needed.")
        }
        .task {
            await refreshSummary()
        }
    }

    private func refreshSummary() async {
        do {
            summary = try await DatabaseMaintenanceService.computeStorageSummary(
                dbManager: env.databaseManager,
                attachmentStorage: env.attachmentStorage
            )
        } catch {
            statusMessage = error.localizedDescription
            isErrorStatus = true
        }
    }

    private func compactDatabase() async {
        isBusy = true
        defer { isBusy = false }
        do {
            try await DatabaseMaintenanceService.compactDatabase(dbManager: env.databaseManager)
            await refreshSummary()
            statusMessage = "Database compacted successfully."
            isErrorStatus = false
        } catch {
            statusMessage = error.localizedDescription
            isErrorStatus = true
        }
    }

    private func reindexAttachments() async {
        isBusy = true
        defer { isBusy = false }
        do {
            let count = try await DatabaseMaintenanceService.reindexDownloadedAttachments(
                dbManager: env.databaseManager,
                attachmentStorage: env.attachmentStorage
            )
            await refreshSummary()
            statusMessage = "Indexed \(count) attachment(s) for full-text search."
            isErrorStatus = false
        } catch {
            statusMessage = error.localizedDescription
            isErrorStatus = true
        }
    }

    private func clearCache(olderThanDays: Int?) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let removed = try await DatabaseMaintenanceService.clearDownloadedAttachmentCache(
                dbManager: env.databaseManager,
                attachmentStorage: env.attachmentStorage,
                olderThanDays: olderThanDays
            )
            ThreadSnapshotCache.shared.invalidateAll()
            env.triggerRefresh([.thread, .inspector])
            await refreshSummary()
            statusMessage = "Removed \(removed) cached IMAP attachment(s)."
            isErrorStatus = false
        } catch {
            statusMessage = error.localizedDescription
            isErrorStatus = true
        }
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"
        panel.nameFieldStringValue = "MailZ-Backup-\(dateFormatter.string(from: Date())).zip"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destURL = panel.url else { return }

        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                try await DatabaseMaintenanceService.exportBackupArchive(
                    dbManager: env.databaseManager,
                    attachmentStorage: env.attachmentStorage,
                    to: destURL
                )
                statusMessage = "Backup exported to \(destURL.lastPathComponent)."
                isErrorStatus = false
            } catch {
                statusMessage = error.localizedDescription
                isErrorStatus = true
            }
        }
    }

    private func restoreBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let sourceURL = panel.url else { return }

        isBusy = true
        Task {
            defer { isBusy = false }
            do {
                try await env.restoreDatabaseBackup(from: sourceURL)
                await refreshSummary()
                statusMessage = "Backup restored from \(sourceURL.lastPathComponent)."
                isErrorStatus = false
            } catch {
                statusMessage = error.localizedDescription
                isErrorStatus = true
            }
        }
    }
}
