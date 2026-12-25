import AppKit
import Combine
import Foundation
import LanraragiKit

@MainActor
final class AppModel: ObservableObject {
    struct LibrarySearchRequest: Equatable {
        let id: UUID
        let profileID: Profile.ID
        let query: String
    }


    let profileStore: ProfileStore
    let savedQueryStore: SavedQueryStore
    @Published var selectedProfileID: Profile.ID?
    @Published var profileEditorMode: ProfileEditorMode?
    @Published var librarySearchRequest: LibrarySearchRequest?
    @Published var activeReaderRoute: ReaderRoute?

    @Published var connectionStatus: ConnectionStatus = .idle
    @Published var duplicates: DuplicateScanViewModel
    let archives: ArchiveLoader
    let thumbnails: ThumbnailLoader
    let activity: ActivityStore
    let tagSuggestions: TagSuggestionStore
    let selection: SelectionModel
    let clients = LANraragiClientProvider.shared

    private var cancellables: Set<AnyCancellable> = []

    init() {
        self.profileStore = ProfileStore()
        self.savedQueryStore = SavedQueryStore()
        self.archives = ArchiveLoader()
        self.thumbnails = ThumbnailLoader()
        self.activity = ActivityStore()
        self.tagSuggestions = TagSuggestionStore()
        self.selection = SelectionModel()
        self.duplicates = DuplicateScanViewModel(thumbnails: thumbnails, archives: archives)
        self.duplicates.activitySink = { [weak self] event in
            self?.activity.add(event)
        }

        // SwiftUI doesn't automatically observe nested ObservableObjects through a parent EnvironmentObject.
        // Forward child changes so views reading nested observable objects update.
        profileStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        savedQueryStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        duplicates.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        activity.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        selection.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    enum ConnectionStatus: Equatable {
        case idle
        case testing
        case ok(ServerInfo)
        case unauthorized
        case failed(String)
    }

    var selectedProfile: Profile? {
        guard let id = selectedProfileID else { return nil }
        return profileStore.profiles.first(where: { $0.id == id })
    }

    func selectFirstIfNeeded() {
        if selectedProfileID == nil {
            selectedProfileID = profileStore.profiles.first?.id
        }
    }

    func testConnection() async {
        guard let profile = selectedProfile else { return }
        connectionStatus = .testing

        do {
            let apiKey = try APIKeyCredential.load(profileID: profile.id)
            let client = LANraragiClient(configuration: .init(
                baseURL: profile.baseURL,
                apiKey: apiKey,
                acceptLanguage: profile.language,
                maxConnectionsPerHost: AppSettings.maxConnectionsPerHost()
            ))
            let info = try await client.getServerInfo()
            connectionStatus = .ok(info)
        } catch LANraragiError.unauthorized {
            connectionStatus = .unauthorized
        } catch {
            connectionStatus = .failed(ErrorPresenter.short(error))
        }
    }

    /// Call after a profile's base URL, language, or API key changes so cached
    /// clients don't keep using stale configuration until app restart.
    func invalidateClients(profileID: Profile.ID) {
        // This cache is invalidated synchronously so a profile editor cannot
        // return while request-heavy paths can still obtain the old client.
        clients.invalidate(profileID: profileID)
        Task {
            await archives.invalidateClient(profileID: profileID)
            await thumbnails.invalidateClient(profileID: profileID)
        }
    }

    func requestLibrarySearch(profileID: Profile.ID, query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        librarySearchRequest = LibrarySearchRequest(id: UUID(), profileID: profileID, query: trimmed)
    }

    func consumeLibrarySearchRequest(id: UUID) {
        guard librarySearchRequest?.id == id else { return }
        librarySearchRequest = nil
    }

    func setActiveReader(profileID: Profile.ID, arcid: String) {
        let trimmed = arcid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        activeReaderRoute = ReaderRoute(profileID: profileID, arcid: trimmed)
    }

    func setActiveReader(_ route: ReaderRoute) {
        activeReaderRoute = route
    }

    func openInLANraragi(route: ReaderRoute) {
        guard
            let profile = profileStore.profiles.first(where: { $0.id == route.profileID }),
            let url = profile.readerURL(for: route.arcid)
        else { return }
        NSWorkspace.shared.open(url)
        activity.add(.init(kind: .action, title: "Opened in LANraragi", detail: route.arcid, component: "Reader"))
    }

    func updateArchiveCover(
        profile: Profile,
        arcid: String,
        page: Int,
        archives: ArchiveLoader? = nil,
        activityTitle: String = "Updated archive cover",
        activityDetail: String? = nil,
        component: String? = nil
    ) async throws {
        try await (archives ?? self.archives).updateThumbnail(profile: profile, arcid: arcid, page: page)
        await thumbnails.invalidate(profile: profile, arcid: arcid)
        CoverThumbInvalidationStore.shared.invalidate(profileID: profile.id, arcid: arcid)
        activity.add(.init(
            kind: .action,
            title: activityTitle,
            detail: activityDetail ?? "\(arcid) • page \(page)",
            component: component
        ))
    }
}
