import AppKit
import SwiftUI
import LanraragiKit

struct ArchiveMetadataEditorView: View {
    let profile: Profile
    let arcid: String
    let initialMeta: ArchiveMetadata?
    let archives: ArchiveLoader
    let onSaved: @MainActor (ArchiveMetadata) -> Void
    let onDelete: @MainActor (String) async throws -> Void
    let onCancel: (@MainActor () -> Void)?
    let onRequestTiming: (@MainActor (
        LibraryRequestTimingOperation,
        Duration,
        LibraryRequestTimingOutcome
    ) -> Void)?
    let isEmbedded: Bool

    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var pluginsVM = PluginsViewModel()

    @State private var isLoading: Bool = false
    @State private var errorText: String?

    @State private var title: String = ""
    @State private var tags: String = ""
    @State private var summary: String = ""
    @State private var loadedTitle: String = ""
    @State private var loadedTags: String = ""
    @State private var loadedSummary: String = ""
    @State private var tagQuery: String = ""
    @State private var tagSuggestions: [TagSuggestionStore.Suggestion] = []
    @State private var suggestionTask: Task<Void, Never>?
    @State private var pageCount: Int = 0
    @State private var coverPage: Int = 1
    @State private var coverStatusText: String?
    @State private var isUpdatingCover: Bool = false
    @State private var isDeleting: Bool = false
    @State private var confirmDelete: Bool = false
    @State private var selectedPluginID: String?
    @State private var pluginArgText: String = ""
    @State private var pluginRunning: Bool = false
    @State private var pluginRunStatus: String?
    @State private var showPluginSettings: Bool = false
    @State private var showSummaryEditor: Bool = false

    init(
        profile: Profile,
        arcid: String,
        initialMeta: ArchiveMetadata?,
        archives: ArchiveLoader,
        onSaved: @escaping @MainActor (ArchiveMetadata) -> Void,
        onDelete: @escaping @MainActor (String) async throws -> Void,
        onCancel: (@MainActor () -> Void)? = nil,
        onRequestTiming: (@MainActor (
            LibraryRequestTimingOperation,
            Duration,
            LibraryRequestTimingOutcome
        ) -> Void)?,
        isEmbedded: Bool = false
    ) {
        self.profile = profile
        self.arcid = arcid
        self.initialMeta = initialMeta
        self.archives = archives
        self.onSaved = onSaved
        self.onDelete = onDelete
        self.onCancel = onCancel
        self.onRequestTiming = onRequestTiming
        self.isEmbedded = isEmbedded
    }

    private var groupedTags: [MetadataTagFormatter.Group] {
        MetadataTagFormatter.grouped(tags: tags)
    }

    private var coverPageRange: ClosedRange<Int> {
        1...max(1, pageCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Edit Metadata")
                    .font(.title2)
                    .bold()
                Spacer()
                Text(arcid)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if let errorText {
                Text("Error: \(errorText)")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Title")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Title", text: $title, axis: .vertical)
                            .lineLimit(1...4)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        DisclosureGroup(isExpanded: $showSummaryEditor) {
                            borderedTextEditor($summary, minHeight: 180)
                                .padding(.top, 4)
                        } label: {
                            HStack(spacing: 8) {
                                Text("Summary")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    Text("empty")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Cover")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 12) {
                            Stepper(
                                "Use page \(coverPage) of \(max(1, pageCount))",
                                value: $coverPage,
                                in: coverPageRange
                            )
                            .disabled(pageCount <= 0)

                            Button(isUpdatingCover ? "Updating…" : "Set cover from page") {
                                Task { await setCoverFromPage() }
                            }
                            .disabled(isLoading || isUpdatingCover || pageCount <= 0)
                        }

                        if pageCount <= 0 {
                            Text("Page count unavailable for this archive.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if let coverStatusText, !coverStatusText.isEmpty {
                            Text(coverStatusText)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Tags")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            TextField("Add tag…", text: $tagQuery)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { addTagFromQuery() }

                            Button("Add") { addTagFromQuery() }
                                .disabled(tagQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if !tagSuggestions.isEmpty {
                            ScrollView(.vertical) {
                                LazyVStack(alignment: .leading, spacing: 6) {
                                    ForEach(tagSuggestions.prefix(12), id: \.value) { s in
                                        Button {
                                            tagQuery = s.value
                                            addTagFromQuery()
                                        } label: {
                                            HStack {
                                                Text(s.value)
                                                    .font(.callout)
                                                Spacer()
                                                Text("\(s.weight)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.vertical, 6)
                                            .padding(.horizontal, 10)
                                            .background(.quaternary.opacity(0.35))
                                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.vertical, 6)
                            }
                            .frame(maxHeight: 140)
                        }

                        HStack {
                            Text("Current tags (\(groupedTags.reduce(0) { $0 + $1.items.count }))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Normalize") {
                                tags = MetadataTagFormatter.normalizedCSV(from: tags)
                            }
                            .disabled(tags.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        if groupedTags.isEmpty {
                            Text("No tags.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            ScrollView(.vertical) {
                                VStack(alignment: .leading, spacing: 12) {
                                    ForEach(groupedTags) { group in
                                        VStack(alignment: .leading, spacing: 8) {
                                            Text(group.title)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                            VStack(alignment: .leading, spacing: 8) {
                                                ForEach(group.items, id: \.self) { item in
                                                    MetadataTagEditorChip(
                                                        text: item.display,
                                                        isLink: isOpenableSourceTag(item),
                                                        onTap: {
                                                            openSourceTag(item)
                                                        }
                                                    ) {
                                                        removeTag(item.rawToken)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                .padding(.vertical, 6)
                            }
                            .frame(maxHeight: 210)
                        }

                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Run plugin on this archive")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 10) {
                            Picker("Plugin", selection: $selectedPluginID) {
                                Text("Select plugin").tag(Optional<String>.none)
                                ForEach(pluginsVM.plugins, id: \.id) { p in
                                    Text(p.title).tag(Optional(p.id))
                                }
                            }
                            .pickerStyle(.menu)
                            .disabled(isLoading || isDeleting || pluginRunning || pluginsVM.plugins.isEmpty)

                            Button("Refresh") {
                                Task { await loadPlugins() }
                            }
                            .disabled(isLoading || isDeleting || pluginRunning)
                        }

                        if let plugin = selectedPlugin {
                            if let d = plugin.description, !d.isEmpty {
                                Text(d)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

                            if !plugin.parameters.isEmpty {
                                DisclosureGroup(isExpanded: $showPluginSettings) {
                                    ScrollView(.vertical) {
                                        VStack(alignment: .leading, spacing: 8) {
                                            ForEach(plugin.parameters) { param in
                                                pluginOptionRow(param)
                                            }
                                        }
                                    }
                                    .frame(maxHeight: 150)
                                    .padding(.top, 4)
                                } label: {
                                    Text("Plugin settings")
                                        .font(.caption.weight(.semibold))
                                }
                            }
                        }

                        TextField(selectedPlugin?.oneshotArg ?? "Plugin URL/arg (optional)", text: $pluginArgText)
                            .textFieldStyle(.roundedBorder)
                            .disabled(isLoading || isDeleting || pluginRunning)

                        HStack {
                            Button(pluginRunning ? "Queueing…" : "Queue Plugin") {
                                queuePluginForArchive()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isLoading || isDeleting || pluginRunning || selectedPluginID == nil)

                            Spacer()
                        }

                        if let pluginRunStatus {
                            Text(pluginRunStatus)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        } else if let status = pluginsVM.statusText {
                            Text(status)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 2)
            }
            .scrollIndicators(.visible)

            HStack {
                Button(isDeleting ? "Deleting…" : "Delete Archive…", role: .destructive) {
                    confirmDelete = true
                }
                .disabled(isLoading || isUpdatingCover || isDeleting || pluginRunning)

                Spacer()
                Button("Cancel") { closeEditor() }
                Button(isLoading ? "Saving…" : "Save") {
                    Task { await save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isLoading || isDeleting || pluginRunning)
            }
        }
        .padding(20)
        .frame(minWidth: isEmbedded ? 520 : 640, minHeight: isEmbedded ? 420 : 520)
        .confirmationDialog(
            "Delete archive?",
            isPresented: $confirmDelete,
            titleVisibility: .visible
        ) {
            Button("Delete \(arcid)", role: .destructive) {
                Task { await deleteArchive() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently removes the archive from LANraragi.")
        }
        .task {
            await loadIfNeeded()
            await loadPlugins()
        }
        .onChange(of: tagQuery) { _, _ in
            queueSuggestionRefresh()
        }
        .onChange(of: summary) { oldValue, newValue in
            let wasEmpty = oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let isEmpty = newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if wasEmpty, !isEmpty {
                showSummaryEditor = true
            }
        }
        .onDisappear {
            suggestionTask?.cancel()
        }
    }

    @ViewBuilder
    private func borderedTextEditor(_ text: Binding<String>, minHeight: CGFloat) -> some View {
        TextEditor(text: text)
            .font(.body)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .padding(6)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
            }
    }

    private func loadIfNeeded() async {
        if let m = initialMeta {
            apply(meta: m)
        } else {
            isLoading = true
            defer { isLoading = false }
            let clock = ContinuousClock()
            let startedAt = clock.now
            do {
                let m = try await archives.metadata(profile: profile, arcid: arcid, forceRefresh: true)
                reportTiming(
                    .metadataRefresh,
                    startedAt: startedAt,
                    clock: clock,
                    outcome: .succeeded
                )
                apply(meta: m)
            } catch {
                reportTiming(
                    .metadataRefresh,
                    startedAt: startedAt,
                    clock: clock,
                    outcome: timingOutcome(for: error)
                )
                if Task.isCancelled { return }
                errorText = ErrorPresenter.short(error)
            }
        }

        let settings = tagSuggestionSettings()
        await appModel.tagSuggestions.prewarm(profile: profile, settings: settings)
    }

    private func apply(meta: ArchiveMetadata) {
        let normalizedTitle = (meta.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedTags = MetadataTagFormatter.normalizedCSV(from: meta.tags ?? "")
        let normalizedSummary = (meta.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        title = normalizedTitle
        tags = normalizedTags
        summary = normalizedSummary

        loadedTitle = normalizedTitle
        loadedTags = normalizedTags
        loadedSummary = normalizedSummary
        showSummaryEditor = !normalizedSummary.isEmpty

        pageCount = max(0, meta.pagecount ?? 0)
        coverPage = min(max(1, coverPage), max(1, pageCount))
        coverStatusText = nil
    }

    private func save() async {
        let editedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let editedTags = MetadataTagFormatter.normalizedCSV(from: tags)
        let editedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasChanges = editedTitle != loadedTitle || editedTags != loadedTags || editedSummary != loadedSummary

        if !hasChanges {
            closeEditor()
            return
        }

        errorText = nil
        isLoading = true
        defer { isLoading = false }

        do {
            guard let updated = try await ArchiveMetadataEditorSaver.save(
                profile: profile,
                arcid: arcid,
                loadedTitle: loadedTitle,
                loadedTags: loadedTags,
                loadedSummary: loadedSummary,
                editedTitle: editedTitle,
                editedTags: editedTags,
                editedSummary: editedSummary,
                archives: archives,
                onRequestTiming: onRequestTiming
            ) else {
                closeEditor()
                return
            }
            onSaved(updated)
            appModel.activity.add(.init(kind: .action, title: "Updated metadata", detail: arcid))
            closeEditor()
        } catch {
            if Task.isCancelled { return }
            errorText = ErrorPresenter.short(error)
            appModel.activity.add(.init(kind: .error, title: "Metadata update failed", detail: "\(arcid)\n\(error)"))
        }
    }

    private func timingOutcome(for error: Error) -> LibraryRequestTimingOutcome {
        if Task.isCancelled || error is CancellationError {
            return .cancelled
        }
        return .failed
    }

    private func reportTiming(
        _ operation: LibraryRequestTimingOperation,
        startedAt: ContinuousClock.Instant,
        clock: ContinuousClock,
        outcome: LibraryRequestTimingOutcome
    ) {
        onRequestTiming?(operation, startedAt.duration(to: clock.now), outcome)
    }

    private func addTagFromQuery() {
        let t = tagQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }

        tags = MetadataTagFormatter.adding(t, to: tags)
        tagQuery = ""
        tagSuggestions = []
    }

    private func removeTag(_ rawToken: String) {
        tags = MetadataTagFormatter.removing(rawToken, from: tags)
    }

    private func isOpenableSourceTag(_ item: MetadataTagFormatter.Item) -> Bool {
        isSourceNamespace(item.namespace) && sourceURL(from: item.value) != nil
    }

    private func openSourceTag(_ item: MetadataTagFormatter.Item) {
        guard isSourceNamespace(item.namespace) else { return }
        guard let url = sourceURL(from: item.value) else { return }
        NSWorkspace.shared.open(url)
    }

    private func isSourceNamespace(_ namespace: String) -> Bool {
        let ns = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ns == "source" || ns == "source_url" || ns == "url"
    }

    private func sourceURL(from raw: String) -> URL? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: .init(charactersIn: "\"'<>"))
        guard !trimmed.isEmpty else { return nil }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? trimmed

        if let url = URL(string: encoded),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           let host = url.host,
           !host.isEmpty {
            return url
        }

        let candidate: String
        if encoded.hasPrefix("//") {
            candidate = "https:" + encoded
        } else {
            candidate = "https://" + encoded
        }

        guard let url = URL(string: candidate),
              let host = url.host,
              host.contains(".") else {
            return nil
        }
        return url
    }

    private func setCoverFromPage() async {
        let boundedPage = min(max(1, coverPage), max(1, pageCount))
        guard pageCount > 0 else { return }

        coverStatusText = nil
        isUpdatingCover = true
        defer { isUpdatingCover = false }

        do {
            try await archives.updateThumbnail(profile: profile, arcid: arcid, page: boundedPage)
            await appModel.thumbnails.invalidate(profile: profile, arcid: arcid)
            CoverThumbInvalidationStore.shared.invalidate(profileID: profile.id, arcid: arcid)

            coverStatusText = "Cover updated to page \(boundedPage)."
            appModel.activity.add(.init(kind: .action, title: "Updated archive cover", detail: "\(arcid) • page \(boundedPage)"))
        } catch {
            if Task.isCancelled { return }
            let short = ErrorPresenter.short(error)
            coverStatusText = "Failed: \(short)"
            appModel.activity.add(.init(kind: .error, title: "Cover update failed", detail: "\(arcid) • page \(boundedPage)\n\(error)"))
        }
    }

    private func deleteArchive() async {
        errorText = nil
        isDeleting = true
        defer { isDeleting = false }

        do {
            try await onDelete(arcid)
            closeEditor()
        } catch {
            if Task.isCancelled { return }
            errorText = ErrorPresenter.short(error)
        }
    }

    private func closeEditor() {
        if let onCancel {
            onCancel()
        } else {
            dismiss()
        }
    }

    private func tagSuggestionSettings() -> TagSuggestionStore.Settings {
        let minWeight = UserDefaults.standard.integer(forKey: "tags.minWeight")
        let ttlHours = max(1, UserDefaults.standard.integer(forKey: "tags.ttlHours"))
        return TagSuggestionStore.Settings(minWeight: minWeight, ttlSeconds: ttlHours * 60 * 60)
    }

    private func queueSuggestionRefresh() {
        suggestionTask?.cancel()
        let query = tagQuery
        suggestionTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(150))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await refreshSuggestions(for: query)
        }
    }

    private func refreshSuggestions(for query: String) async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            await MainActor.run { tagSuggestions = [] }
            return
        }

        let settings = tagSuggestionSettings()

        let sugg = await appModel.tagSuggestions.suggestions(profile: profile, settings: settings, prefix: q, limit: 20)
        guard !Task.isCancelled, tagQuery == query else { return }
        await MainActor.run { tagSuggestions = sugg }
    }

    private func loadPlugins() async {
        await pluginsVM.load(profile: profile)
        if let selectedPluginID, pluginsVM.plugins.contains(where: { $0.id == selectedPluginID }) {
            return
        }
        selectedPluginID = pluginsVM.plugins.first?.id
    }

    private func queuePluginForArchive() {
        guard let pluginID = selectedPluginID else { return }
        let prePluginSignature = PluginMetadataSupport.signature(title: title, tags: tags, summary: summary)
        pluginRunning = true
        pluginRunStatus = "Queueing plugin job…"

        Task {
            do {
                let job = try await pluginsVM.queue(profile: profile, pluginID: pluginID, arcid: arcid, arg: pluginArgText)
                pluginsVM.trackQueuedJob(profile: profile, pluginID: pluginID, arcid: arcid, jobID: job.job)
                await MainActor.run {
                    pluginRunning = false
                    pluginRunStatus = job.job > 0
                        ? "Queued job \(job.job)."
                        : "Plugin executed (server did not return a trackable job id)."
                }
                let detail = job.job > 0
                    ? "\(pluginID) • \(arcid) • job \(job.job)"
                    : "\(pluginID) • \(arcid) • executed (no job id returned)"
                appModel.activity.add(.init(kind: .action, title: "Plugin job queued", detail: detail))

                if job.job > 0 {
                    let completion = await pluginsVM.waitForJobCompletion(profile: profile, jobID: job.job)
                    switch completion.state {
                    case .finished:
                        await handleQueuedPluginResult(
                            completion.metadataResult ?? .missing,
                            pluginID: pluginID,
                            jobID: job.job,
                            previousSignature: prePluginSignature
                        )
                    case .failed:
                        await reportQueuedPluginFailure(completion.metadataResult, pluginID: pluginID, jobID: job.job)
                    case .queued, .running, .unknown:
                        _ = await refreshMetadataAfterPlugin(
                            status: "Plugin job \(job.job) has an indeterminate outcome. Metadata refreshed.",
                            previousSignature: prePluginSignature,
                            unchangedStatus: "Plugin job \(job.job) has an indeterminate outcome. No metadata changes detected."
                        )
                        appModel.activity.add(.init(
                            kind: .warning,
                            title: "Plugin job outcome indeterminate",
                            detail: "\(pluginID) • \(arcid) • job \(job.job) • \(completion.state.rawValue)"
                        ))
                    }
                } else {
                    _ = await refreshMetadataAfterPlugin(
                        status: "Plugin completed. Metadata refreshed.",
                        previousSignature: prePluginSignature
                    )
                }
            } catch {
                await MainActor.run {
                    pluginRunning = false
                    pluginRunStatus = "Failed: \(ErrorPresenter.short(error))"
                }
                appModel.activity.add(.init(kind: .error, title: "Plugin queue failed", detail: "\(pluginID) • \(arcid)\n\(error)"))
            }
        }
    }

    private func handleQueuedPluginResult(
        _ result: QueuedPluginMetadataResult,
        pluginID: String,
        jobID: Int,
        previousSignature: String
    ) async {
        switch result {
        case .patch(let patch):
            await applyQueuedPluginPatch(patch, pluginID: pluginID, jobID: jobID)
        case .noChanges:
            await MainActor.run {
                pluginRunStatus = "Plugin completed. No metadata changes returned."
            }
            appModel.activity.add(.init(
                kind: .action,
                title: "Plugin completed with no metadata changes",
                detail: "\(pluginID) • \(arcid) • job \(jobID)"
            ))
        case .failed:
            await reportQueuedPluginFailure(result, pluginID: pluginID, jobID: jobID)
        case .missing:
            if result.shouldRefreshServerMetadata {
                _ = await refreshMetadataAfterPlugin(
                    status: "Plugin job \(jobID) result unavailable. Server metadata refreshed.",
                    previousSignature: previousSignature,
                    unchangedStatus: "Plugin job \(jobID) result unavailable. No server metadata changes detected."
                )
            }
            appModel.activity.add(.init(
                kind: .warning,
                title: "Plugin result unavailable",
                detail: "\(pluginID) • \(arcid) • job \(jobID) • server metadata refresh attempted without rerunning"
            ))
        case .malformed:
            await MainActor.run {
                pluginRunStatus = "Plugin job \(jobID) returned malformed metadata. Metadata was not applied."
            }
            appModel.activity.add(.init(
                kind: .warning,
                title: "Malformed plugin result",
                detail: "\(pluginID) • \(arcid) • job \(jobID)"
            ))
        case .nonMetadata(let type):
            let suffix = type.map { " (\($0))" } ?? ""
            await MainActor.run {
                pluginRunStatus = "Plugin completed\(suffix). No metadata output to apply."
            }
            appModel.activity.add(.init(
                kind: .action,
                title: "Non-metadata plugin completed",
                detail: "\(pluginID) • \(arcid) • job \(jobID)\(suffix)"
            ))
        }
    }

    private func applyQueuedPluginPatch(
        _ patch: PluginMetadataPatch,
        pluginID: String,
        jobID: Int
    ) async {
        do {
            let current = try await archives.metadata(profile: profile, arcid: arcid, forceRefresh: true)
            let currentTitle = (current.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let currentTags = MetadataTagFormatter.normalizedCSV(from: current.tags ?? "")
            let currentSummary = (current.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            let updatedTitle = patch.title ?? currentTitle
            let updatedSummary = patch.summary ?? currentSummary
            let updatedTags = patch.tags.map {
                PluginMetadataSupport.mergingTags(existing: currentTags, additions: $0)
            } ?? currentTags

            let currentSignature = PluginMetadataSupport.signature(
                title: currentTitle,
                tags: currentTags,
                summary: currentSummary
            )
            let updatedSignature = PluginMetadataSupport.signature(
                title: updatedTitle,
                tags: updatedTags,
                summary: updatedSummary
            )
            guard currentSignature != updatedSignature else {
                await MainActor.run {
                    apply(meta: current)
                    pluginRunStatus = "Plugin completed. Returned metadata is unchanged."
                }
                appModel.activity.add(.init(
                    kind: .action,
                    title: "Plugin completed with no metadata changes",
                    detail: "\(pluginID) • \(arcid) • job \(jobID)"
                ))
                return
            }

            let updated = try await archives.updateMetadata(
                profile: profile,
                arcid: arcid,
                title: updatedTitle,
                tags: updatedTags,
                summary: updatedSummary
            )
            await MainActor.run {
                apply(meta: updated)
                onSaved(updated)
                pluginRunStatus = "Plugin output applied and metadata refreshed."
            }
            appModel.activity.add(.init(
                kind: .action,
                title: "Plugin output applied",
                detail: "\(pluginID) • \(arcid) • job \(jobID)"
            ))
        } catch {
            await MainActor.run {
                pluginRunStatus = "Plugin completed, but output apply failed: \(ErrorPresenter.short(error))"
            }
            appModel.activity.add(.init(
                kind: .warning,
                title: "Plugin output apply failed",
                detail: "\(pluginID) • \(arcid) • job \(jobID)\n\(error)"
            ))
        }
    }

    private func reportQueuedPluginFailure(
        _ result: QueuedPluginMetadataResult?,
        pluginID: String,
        jobID: Int
    ) async {
        let message = result?.failureMessage
        await MainActor.run {
            pluginRunStatus = message.map { "Plugin job \(jobID) failed: \($0)" }
                ?? "Plugin job \(jobID) failed."
        }
        appModel.activity.add(.init(
            kind: .warning,
            title: "Plugin job failed",
            detail: ["\(pluginID) • \(arcid) • job \(jobID)", message].compactMap { $0 }.joined(separator: "\n")
        ))
    }

    private func refreshMetadataAfterPlugin(
        status: String,
        previousSignature: String? = nil,
        unchangedStatus: String = "Plugin completed. No metadata changes detected."
    ) async -> Bool {
        do {
            var updated: ArchiveMetadata?
            for attempt in 0..<6 {
                let latest = try await archives.metadata(profile: profile, arcid: arcid, forceRefresh: true)
                updated = latest
                if let previousSignature {
                    let latestSignature = PluginMetadataSupport.signature(
                        title: latest.title ?? "",
                        tags: latest.tags ?? "",
                        summary: latest.summary ?? ""
                    )
                    if latestSignature != previousSignature {
                        break
                    }
                    if attempt < 5 {
                        try? await Task.sleep(for: .seconds(1))
                    }
                } else {
                    break
                }
            }

            guard let updated else { return false }
            let changed = previousSignature.map {
                PluginMetadataSupport.signature(title: updated.title ?? "", tags: updated.tags ?? "", summary: updated.summary ?? "") != $0
            } ?? true
            await MainActor.run {
                if changed {
                    apply(meta: updated)
                    pluginRunStatus = status
                } else {
                    apply(meta: updated)
                    pluginRunStatus = unchangedStatus
                }
            }
            if changed {
                appModel.activity.add(.init(kind: .action, title: "Plugin metadata refreshed", detail: arcid))
            } else {
                appModel.activity.add(.init(kind: .action, title: "Plugin completed with no metadata changes", detail: arcid))
            }
            return changed
        } catch {
            await MainActor.run {
                pluginRunStatus = "Plugin finished, but refresh failed: \(ErrorPresenter.short(error))"
            }
            appModel.activity.add(.init(kind: .warning, title: "Plugin refresh failed", detail: "\(arcid)\n\(error)"))
            return false
        }
    }

    private var selectedPlugin: PluginInfo? {
        guard let id = selectedPluginID else { return nil }
        return pluginsVM.plugins.first(where: { $0.id == id })
    }

    @ViewBuilder
    private func pluginOptionRow(_ param: PluginInfo.Parameter) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let option = PluginMetadataSupport.optionPresentation(for: param)
            if option.isBoolean, let boolValue = option.booleanValue {
                Toggle(isOn: .constant(boolValue)) {
                    Text(option.name)
                        .font(.caption2.weight(.semibold))
                }
                .toggleStyle(.switch)
                .disabled(true)
            } else {
                Text(option.name)
                    .font(.caption2.weight(.semibold))
                TextField("", text: .constant(option.valueText))
                    .textFieldStyle(.roundedBorder)
                    .disabled(true)
                    .font(.caption2.monospaced())
            }
            if let desc = param.description, !desc.isEmpty {
                Text(desc)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private struct MetadataTagEditorChip: View {
    let text: String
    let isLink: Bool
    let onTap: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button {
                onTap()
            } label: {
                Text(text)
                    .font(.callout)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(isLink ? .blue : .primary)
            }
            .buttonStyle(.plain)
            .disabled(!isLink)
            .help(isLink ? "Open source URL" : "")

            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove tag")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
        }
    }
}

private enum MetadataTagFormatter {
    struct Item: Hashable {
        let namespace: String
        let value: String
        let display: String
        let rawToken: String
    }

    struct Group: Identifiable, Hashable {
        let id: String
        let title: String
        let items: [Item]
    }

    private static let humanDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    private static let dateOnlyParsers: [DateFormatter] = {
        func make(_ format: String) -> DateFormatter {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = format
            return f
        }
        return [
            make("yyyy-MM-dd"),
            make("yyyy/MM/dd"),
        ]
    }()

    static func grouped(tags: String) -> [Group] {
        let items = sortedItems(from: tags)
        let grouped = Dictionary(grouping: items) { groupKey(namespace: $0.namespace) }
        let keys = grouped.keys.sorted(by: sortGroupKeys)

        return keys.map { key in
            let title = (key == "tag") ? "Tags" : key
            let values = grouped[key] ?? []
            return Group(id: key, title: title, items: values)
        }
    }

    static func normalizedCSV(from tags: String) -> String {
        sortedItems(from: tags).map(\.rawToken).joined(separator: ", ")
    }

    static func adding(_ rawToken: String, to tags: String) -> String {
        let candidate = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return normalizedCSV(from: tags) }
        return normalizedCSV(from: tags + (tags.isEmpty ? "" : ", ") + candidate)
    }

    static func removing(_ rawToken: String, from tags: String) -> String {
        let target = rawToken.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty else { return normalizedCSV(from: tags) }

        let kept = sortedItems(from: tags)
            .filter { $0.rawToken.lowercased() != target }
            .map(\.rawToken)
        return kept.joined(separator: ", ")
    }

    private static func sortedItems(from tags: String) -> [Item] {
        let raw = TagParsing.tokens(tags)

        var seen: Set<String> = []
        var out: [Item] = []
        out.reserveCapacity(raw.count)

        for tok in raw {
            guard let item = makeItem(from: tok) else { continue }
            if seen.insert(item.rawToken.lowercased()).inserted {
                out.append(item)
            }
        }

        out.sort { a, b in
            let aKey = groupKey(namespace: a.namespace)
            let bKey = groupKey(namespace: b.namespace)
            if aKey != bKey { return sortGroupKeys(aKey, bKey) }

            let byDisplay = a.display.localizedCaseInsensitiveCompare(b.display)
            if byDisplay != .orderedSame { return byDisplay == .orderedAscending }
            return a.rawToken.localizedCaseInsensitiveCompare(b.rawToken) == .orderedAscending
        }

        return out
    }

    private static func makeItem(from token: String) -> Item? {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let (namespace, value) = splitNamespace(trimmed)
        let canonicalToken = namespace.isEmpty ? value : "\(namespace):\(value)"
        guard !canonicalToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let display: String
        if isDateNamespace(namespace), let d = parseDateValue(value) {
            display = "\(namespace):\(humanDateFormatter.string(from: d))"
        } else {
            display = canonicalToken
        }

        return Item(namespace: namespace, value: value, display: display, rawToken: canonicalToken)
    }

    private static func groupKey(namespace: String) -> String {
        let key = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return key.isEmpty ? "tag" : key
    }

    private static func sortGroupKeys(_ a: String, _ b: String) -> Bool {
        if a == "tag", b != "tag" { return true }
        if a != "tag", b == "tag" { return false }
        return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
    }

    private static func splitNamespace(_ token: String) -> (String, String) {
        guard let idx = token.firstIndex(of: ":") else { return ("", token) }
        let ns = String(token[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(token[token.index(after: idx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (ns, value)
    }

    private static func isDateNamespace(_ namespace: String) -> Bool {
        let ns = namespace.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ns == "date_added" || ns == "dateadded" || ns == "date"
    }

    private static func parseDateValue(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: .init(charactersIn: "\"'"))

        if let rawNum = Int64(trimmed) {
            let seconds: TimeInterval
            if rawNum > 1_000_000_000_000 {
                seconds = TimeInterval(rawNum) / 1000.0
            } else {
                seconds = TimeInterval(rawNum)
            }
            return Date(timeIntervalSince1970: seconds)
        }

        for f in dateOnlyParsers {
            if let d = f.date(from: trimmed) {
                return d
            }
        }

        return nil
    }
}

enum ArchiveMetadataEditorSaver {
    @MainActor
    static func save(
        profile: Profile,
        arcid: String,
        loadedTitle: String,
        loadedTags: String,
        loadedSummary: String,
        editedTitle: String,
        editedTags: String,
        editedSummary: String,
        archives: ArchiveLoader,
        onRequestTiming: (@MainActor (
            LibraryRequestTimingOperation,
            Duration,
            LibraryRequestTimingOutcome
        ) -> Void)? = nil
    ) async throws -> ArchiveMetadata? {
        let trimmedLoadedTitle = loadedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedLoadedTags = MetadataTagFormatter.normalizedCSV(from: loadedTags)
        let trimmedLoadedSummary = loadedSummary.trimmingCharacters(in: .whitespacesAndNewlines)

        let trimmedEditedTitle = editedTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEditedTags = MetadataTagFormatter.normalizedCSV(from: editedTags)
        let trimmedEditedSummary = editedSummary.trimmingCharacters(in: .whitespacesAndNewlines)

        let hasChanges =
            trimmedEditedTitle != trimmedLoadedTitle ||
            normalizedEditedTags != normalizedLoadedTags ||
            trimmedEditedSummary != trimmedLoadedSummary
        if !hasChanges {
            return nil
        }

        let refreshClock = ContinuousClock()
        let refreshStartedAt = refreshClock.now
        let latest: ArchiveMetadata
        do {
            latest = try await archives.metadata(profile: profile, arcid: arcid, forceRefresh: true)
            onRequestTiming?(.metadataRefresh, refreshStartedAt.duration(to: refreshClock.now), .succeeded)
        } catch {
            let outcome: LibraryRequestTimingOutcome = (Task.isCancelled || error is CancellationError) ? .cancelled : .failed
            onRequestTiming?(.metadataRefresh, refreshStartedAt.duration(to: refreshClock.now), outcome)
            throw error
        }

        let latestTitle = (latest.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let latestSummary = (latest.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let titleToSend = (trimmedEditedTitle != trimmedLoadedTitle) ? trimmedEditedTitle : latestTitle
        let summaryToSend = (trimmedEditedSummary != trimmedLoadedSummary) ? trimmedEditedSummary : latestSummary
        let tagsToSend = mergedTags(
            loaded: normalizedLoadedTags,
            edited: normalizedEditedTags,
            latestRaw: latest.tags ?? ""
        )

        let updateClock = ContinuousClock()
        let updateStartedAt = updateClock.now
        do {
            let updated = try await archives.updateMetadata(
                profile: profile,
                arcid: arcid,
                title: titleToSend,
                tags: tagsToSend,
                summary: summaryToSend
            )
            onRequestTiming?(.metadataUpdate, updateStartedAt.duration(to: updateClock.now), .succeeded)
            return updated
        } catch {
            let outcome: LibraryRequestTimingOutcome = (Task.isCancelled || error is CancellationError) ? .cancelled : .failed
            onRequestTiming?(.metadataUpdate, updateStartedAt.duration(to: updateClock.now), outcome)
            throw error
        }
    }

    static func mergedTags(loaded: String, edited: String, latestRaw: String) -> String {
        if edited == loaded {
            return latestRaw
        }

        let loadedTokens = TagParsing.tokens(loaded)
        let editedTokens = TagParsing.tokens(edited)
        let loadedLower = Set(loadedTokens.map { $0.lowercased() })
        let editedLower = Set(editedTokens.map { $0.lowercased() })
        let addedTokens = editedTokens.filter { !loadedLower.contains($0.lowercased()) }
        let removedLower = loadedLower.subtracting(editedLower)

        if addedTokens.isEmpty && removedLower.isEmpty {
            return MetadataTagFormatter.normalizedCSV(from: latestRaw)
        }

        var merged = TagParsing.tokens(latestRaw).filter { !removedLower.contains($0.lowercased()) }
        var seenLower = Set(merged.map { $0.lowercased() })
        for token in addedTokens where seenLower.insert(token.lowercased()).inserted {
            merged.append(token)
        }
        return MetadataTagFormatter.normalizedCSV(from: merged.joined(separator: ", "))
    }
}
