import AppKit
import SwiftUI
import LanraragiKit

struct ReaderView: View {
    @EnvironmentObject private var appModel: AppModel
    @Environment(\.dismiss) private var dismiss

    let route: ReaderRoute

    @AppStorage("reader.autoAdvanceEnabled") private var autoAdvanceEnabled: Bool = false
    @AppStorage("reader.autoAdvanceSeconds") private var autoAdvanceSeconds: Double = 10
    @AppStorage("reader.readingDirection") private var readingDirectionRaw: String = ReaderDirection.ltr.rawValue
    @AppStorage("reader.twoPageSpread") private var twoPageSpread: Bool = false
    @AppStorage("reader.fitMode") private var fitModeRaw: String = ReaderFitMode.fit.rawValue
    @AppStorage("reader.zoomPercent") private var zoomPercent: Double = 100
    @AppStorage("reader.sidebarVisible") private var sidebarVisible: Bool = false

    @State private var pages: [URL] = []
    @State private var pageIndex: Int = 0

    @State private var image: NSImage?
    @State private var imageB: NSImage?
    @State private var imagePixelSize: CGSize?
    @State private var imageBPixelSize: CGSize?
    @State private var errorText: String?

    @State private var countdownRemaining: Int?
    @State private var timerTask: Task<Void, Never>?
    @State private var loadTask: Task<Void, Never>?
    @State private var archiveLoadOwnership = ImageLoadOwnership()
    @State private var positionedRoute: ReaderRoute?
    @State private var pageLoadOwnership = ImageLoadOwnership()
    @State private var prefetchTask: Task<Void, Never>?

    @AppStorage("reader.showStamps") private var showStamps: Bool = true
    @State private var currentStamps: [Stamp] = []
    @State private var stampedPages: Set<Int> = []
    @State private var stampsSupported: Bool = true
    @State private var addStampMode: Bool = false
    @State private var stampEditor: StampEditorRoute?
    @State private var stampsTask: Task<Void, Never>?

    enum StampEditorRoute: Identifiable {
        case new(page: Int, x: Double, y: Double)
        case edit(Stamp)

        var id: String {
            switch self {
            case .new(let page, let x, let y): return "new-\(page)-\(x)-\(y)"
            case .edit(let stamp): return "edit-\(stamp.id)"
            }
        }
    }
    // Reserved for future in-reader UI toggles.
    // (Toolbar items should remain stable; avoid hiding controls unexpectedly.)

    private static let autoAdvanceMinSeconds: Double = 10
    private static let autoAdvanceMaxSeconds: Double = 60

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(nsColor: .windowBackgroundColor),
                    Color(nsColor: .controlBackgroundColor).opacity(0.85),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            HStack(spacing: 0) {
                if sidebarVisible && !pages.isEmpty, let profile = currentProfile {
                    ReaderPageSidebar(
                        profile: profile,
                        arcid: route.arcid,
                        pages: pages,
                        currentIndex: pageIndex,
                        stampedPages: showStamps ? stampedPages : [],
                        onJump: { idx in
                            pageIndex = ReaderNavigation.normalizedIndex(
                                idx,
                                pageCount: pages.count,
                                twoPageSpread: twoPageSpread
                            )
                            restartAutoAdvance()
                        },
                        onSetCover: { setPageAsCover(pageNumber: $0) }
                    )
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
                content
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(KeyDownCatcher { handleKeyDown($0) }.frame(width: 0, height: 0))
            }
            .animation(.easeInOut(duration: 0.2), value: sidebarVisible)
        }
        .navigationTitle("")
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    pageNavigationToolbarControl
                    if route.tank != nil {
                        tankNavigationToolbarControl
                    }
                }
            }

            ToolbarItem(placement: .navigation) {
                Button {
                    sidebarVisible.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .imageScale(.medium)
                        .foregroundStyle(sidebarVisible ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)
                .help(sidebarVisible ? "Hide page filmstrip" : "Show page filmstrip")
                .disabled(pages.isEmpty)
            }

            ToolbarItemGroup(placement: .primaryAction) {
                autoAdvanceToolbarControl

                stampsToolbarMenu

                Menu {
                    Toggle("Two-page spread", isOn: $twoPageSpread)

                    Divider()

                    Picker("Fit", selection: $fitModeRaw) {
                        ForEach(ReaderFitMode.allCases) { m in
                            Text(m.title).tag(m.rawValue)
                        }
                    }

                    Menu("Zoom") {
                        Button("Increase") {
                            increaseZoom()
                        }
                        .keyboardShortcut("=", modifiers: [.command])

                        Button("Decrease") {
                            decreaseZoom()
                        }
                        .keyboardShortcut("-", modifiers: [.command])

                        Divider()

                        Button("Reset") {
                            resetZoom()
                        }
                        .keyboardShortcut("0", modifiers: [.command])
                    }

                    Text("Current zoom: \(Int(zoomPercent.rounded()))%")

                    Divider()

                    Button("Open in LANraragi") {
                        openInLANraragi()
                    }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                } label: {
                    Image(systemName: "rectangle.3.group")
                        .imageScale(.medium)
                }
                .help("Reader view options")
            }
        }
        .onMoveCommand { dir in
            switch dir {
            case .left:
                performNavigation(.moveLeft, userInitiated: true)
            case .right:
                performNavigation(.moveRight, userInitiated: true)
            default:
                break
            }
        }
        .task(id: route) {
            await loadArchive()
        }
        .onAppear {
            clampAutoAdvanceSecondsIfNeeded()
        }
        .onChange(of: pageIndex) { _, _ in
            loadCurrentPage()
            reloadStamps()
            restartAutoAdvance()
        }
        .sheet(item: $stampEditor) { route in
            StampEditorSheet(
                route: route,
                onSave: { text in commitStampEdit(route: route, content: text) },
                onDelete: {
                    if case .edit(let stamp) = route {
                        removeStamp(stamp)
                    }
                }
            )
        }
        .onChange(of: twoPageSpread) { _, enabled in
            let normalized = ReaderNavigation.normalizedIndex(
                pageIndex,
                pageCount: pages.count,
                twoPageSpread: enabled
            )
            if normalized != pageIndex {
                // The pageIndex observer owns the reload and timer restart when
                // normalization changes the selection.
                pageIndex = normalized
            } else {
                // No pageIndex notification will fire, so update in place.
                loadCurrentPage()
                restartAutoAdvance()
            }
        }
        .onChange(of: fitModeRaw) { _, _ in
            restartAutoAdvance()
        }
        .onChange(of: zoomPercent) { _, _ in
            restartAutoAdvance()
        }
        .onChange(of: autoAdvanceEnabled) { _, _ in
            restartAutoAdvance()
        }
        .onChange(of: stampEditor != nil) { _, _ in
            restartAutoAdvance()
        }
        .onChange(of: autoAdvanceSeconds) { _, newValue in
            let clamped = min(Self.autoAdvanceMaxSeconds, max(Self.autoAdvanceMinSeconds, newValue))
            if clamped != newValue {
                autoAdvanceSeconds = clamped
                return
            }
            restartAutoAdvance()
        }
        .onChange(of: readingDirectionRaw) { _, _ in
            restartAutoAdvance()
        }
        .onDisappear {
            timerTask?.cancel()
            loadTask?.cancel()
            archiveLoadOwnership.invalidate()
            pageLoadOwnership.invalidate()
            prefetchTask?.cancel()
            stampsTask?.cancel()
        }
    }

    private var stampsToolbarMenu: some View {
        Menu {
            Toggle("Show stamps", isOn: $showStamps)

            Toggle("Add stamp on click", isOn: $addStampMode)
                .disabled(twoPageSpread || !stampsSupported)

            if twoPageSpread {
                Text("Stamps are hidden in two-page spread")
            }

            if !currentStamps.isEmpty {
                Divider()
                ForEach(currentStamps) { stamp in
                    Menu(stamp.content.isEmpty ? "(no text)" : stamp.content) {
                        Button("Edit…") { stampEditor = .edit(stamp) }
                        Button("Delete", role: .destructive) { removeStamp(stamp) }
                    }
                }
            }
        } label: {
            Image(systemName: currentStamps.isEmpty ? "seal" : "seal.fill")
                .imageScale(.medium)
                .foregroundStyle(addStampMode ? Color.accentColor : Color.primary)
        }
        .help(stampsSupported ? "Stamps on this page (\(currentStamps.count))" : "Stamps require a newer LANraragi server")
        .disabled(pages.isEmpty || !stampsSupported)
    }

    private var readingDirection: ReaderDirection {
        ReaderDirection(rawValue: readingDirectionRaw) ?? .ltr
    }

    private var currentProfile: Profile? {
        appModel.profileStore.profiles.first(where: { $0.id == route.profileID })
    }

    private var fitMode: ReaderFitMode {
        ReaderFitMode(rawValue: fitModeRaw) ?? .fit
    }

    private var canGoNext: Bool {
        if case .page = ReaderNavigation.advance(
            from: pageIndex,
            pageCount: pages.count,
            twoPageSpread: twoPageSpread
        ) {
            return true
        }
        return false
    }

    private var canGoPrevious: Bool {
        if case .page = ReaderNavigation.retreat(
            from: pageIndex,
            pageCount: pages.count,
            twoPageSpread: twoPageSpread
        ) {
            return true
        }
        return false
    }

    private var tankIndex: Int? {
        route.tank?.index(of: route.arcid)
    }

    private var previousArchiveInTank: String? {
        route.tank?.archiveBefore(route.arcid)
    }

    private var nextArchiveInTank: String? {
        route.tank?.archiveAfter(route.arcid)
    }

    private func navigationDestination(
        for input: ReaderNavigationInput,
        userInitiated: Bool = true
    ) -> ReaderNavigationDestination {
        ReaderNavigation.destination(
            for: input,
            from: pageIndex,
            pageCount: pages.count,
            twoPageSpread: twoPageSpread,
            rightToLeft: readingDirection == .rtl,
            route: route,
            userInitiated: userInitiated
        )
    }

    private func canNavigate(_ input: ReaderNavigationInput) -> Bool {
        navigationDestination(for: input) != .boundary
    }

    private func openTankArchive(_ arcid: String, startAtLastPage: Bool = false) {
        guard let tank = route.tank,
              let destination = tank.readerRoute(
                  profileID: route.profileID,
                  startingAt: arcid,
                  startAtLastPage: startAtLastPage
              ) else { return }
        appModel.setActiveReader(destination)
    }

    private var tankNavigationToolbarControl: some View {
        HStack(spacing: 10) {
            Button {
                if readingDirection == .rtl {
                    if let nextArchiveInTank { openTankArchive(nextArchiveInTank) }
                } else if let previousArchiveInTank {
                    openTankArchive(previousArchiveInTank)
                }
            } label: {
                Image(systemName: "chevron.left.2")
                    .imageScale(.medium)
            }
            .buttonStyle(.borderless)
            .disabled((readingDirection == .rtl ? nextArchiveInTank : previousArchiveInTank) == nil)
            .help(readingDirection == .rtl ? "Next archive" : "Previous archive")
            .accessibilityLabel(readingDirection == .rtl ? "Next archive" : "Previous archive")

            Menu {
                if let tank = route.tank {
                    ForEach(Array(tank.archives.enumerated()), id: \.offset) { index, arcid in
                        Button {
                            if arcid != route.arcid {
                                openTankArchive(arcid)
                            }
                        } label: {
                            if arcid == route.arcid {
                                Label(
                                    "\(index + 1). \(tank.displayTitle(for: arcid, position: index + 1))",
                                    systemImage: "checkmark"
                                )
                            } else {
                                Text("\(index + 1). \(tank.displayTitle(for: arcid, position: index + 1))")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "books.vertical")
                        .imageScale(.small)
                    if let tank = route.tank, let tankIndex {
                        Text("\(tankIndex + 1)/\(tank.archives.count)")
                            .font(.callout.monospacedDigit())
                    }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(route.tank.map { "Tankoubon: \($0.name)" } ?? "Tankoubon")
            .accessibilityLabel(route.tank.map { tank in
                let position = (tankIndex ?? 0) + 1
                return "\(tank.name), archive \(position) of \(tank.archives.count)"
            } ?? "Tankoubon archives")

            Button {
                if readingDirection == .rtl {
                    if let previousArchiveInTank { openTankArchive(previousArchiveInTank) }
                } else if let nextArchiveInTank {
                    openTankArchive(nextArchiveInTank)
                }
            } label: {
                Image(systemName: "chevron.right.2")
                    .imageScale(.medium)
            }
            .buttonStyle(.borderless)
            .disabled((readingDirection == .rtl ? previousArchiveInTank : nextArchiveInTank) == nil)
            .help(readingDirection == .rtl ? "Previous archive" : "Next archive")
            .accessibilityLabel(readingDirection == .rtl ? "Previous archive" : "Next archive")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.3))
        .clipShape(Capsule())
    }

    private var clampedAutoAdvanceSeconds: Double {
        min(Self.autoAdvanceMaxSeconds, max(Self.autoAdvanceMinSeconds, autoAdvanceSeconds))
    }

    private var activeCountdownSeconds: Int {
        countdownRemaining ?? Int(clampedAutoAdvanceSeconds.rounded())
    }

    private var autoAdvanceDisplayedSeconds: Int {
        autoAdvanceEnabled ? activeCountdownSeconds : Int(clampedAutoAdvanceSeconds.rounded())
    }

    private var leftToolbarHelp: String {
        navigationHelp(for: .toolbarLeft)
    }

    private var rightToolbarHelp: String {
        navigationHelp(for: .toolbarRight)
    }

    private func navigationHelp(for input: ReaderNavigationInput) -> String {
        let action = ReaderNavigation.action(
            for: input,
            rightToLeft: readingDirection == .rtl
        )
        let defaultHelp = action == .advance ? "Next page" : "Previous page"
        let decision = ReaderNavigation.decision(
            for: input,
            from: pageIndex,
            pageCount: pages.count,
            twoPageSpread: twoPageSpread,
            rightToLeft: readingDirection == .rtl
        )
        switch decision {
        case .endOfArchive where nextArchiveInTank != nil:
            return "Next archive"
        case .startOfArchive where previousArchiveInTank != nil:
            return "Previous archive"
        default:
            return defaultHelp
        }
    }

    private var canGoLeftFromToolbar: Bool {
        canNavigate(.toolbarLeft)
    }

    private var canGoRightFromToolbar: Bool {
        canNavigate(.toolbarRight)
    }

    private var pageNavigationToolbarControl: some View {
        HStack(spacing: 10) {
            Button {
                performNavigation(.toolbarLeft, userInitiated: true)
            } label: {
                Image(systemName: "chevron.left")
                    .imageScale(.medium)
            }
            .buttonStyle(.borderless)
            .disabled(!canGoLeftFromToolbar)
            .help(leftToolbarHelp)

            Text(pageCountText)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .center)

            Button {
                performNavigation(.toolbarRight, userInitiated: true)
            } label: {
                Image(systemName: "chevron.right")
                    .imageScale(.medium)
            }
            .buttonStyle(.borderless)
            .disabled(!canGoRightFromToolbar)
            .help(rightToolbarHelp)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.3))
        .clipShape(Capsule())
    }

    @ViewBuilder
    private var content: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(.thinMaterial)

            if let errorText {
                Text(errorText)
                    .foregroundStyle(.red)
                    .padding(16)
            } else if image != nil {
                ReaderCanvas(
                    image: image,
                    imageB: twoPageSpread ? imageB : nil,
                    pixelSize: imagePixelSize,
                    pixelSizeB: twoPageSpread ? imageBPixelSize : nil,
                    fitMode: fitMode,
                    zoomPercent: zoomPercent,
                    rtl: readingDirection == .rtl,
                    stamps: (showStamps && !twoPageSpread) ? currentStamps : [],
                    addStampMode: addStampMode && !twoPageSpread,
                    onAddStamp: { x, y in
                        stampEditor = .new(page: pageIndex + 1, x: x, y: y)
                    },
                    onSelectStamp: { stamp in
                        stampEditor = .edit(stamp)
                    }
                )
                .padding(10)
            } else {
                ProgressView()
                    .padding(20)
            }

            clickZones
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var clickZones: some View {
        HStack(spacing: 0) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    performNavigation(.clickLeft, userInitiated: true)
                }

            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    performNavigation(.clickRight, userInitiated: true)
                }
        }
        // In add-stamp mode clicks must reach the page image, not turn pages.
        .allowsHitTesting(!pages.isEmpty && !addStampMode)
        .help("Click to change pages")
    }

    private var pageCountText: String {
        guard !pages.isEmpty else { return "—/—" }
        return "\(pageIndex + 1)/\(pages.count)"
    }

    private var autoAdvanceToolbarControl: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                Button {
                    autoAdvanceEnabled.toggle()
                } label: {
                    Image(systemName: autoAdvanceEnabled ? "clock.badge.checkmark" : "clock")
                        .imageScale(.medium)
                }
                .buttonStyle(.borderless)
                .help("Toggle auto page turn")

                Slider(
                    value: $autoAdvanceSeconds,
                    in: Self.autoAdvanceMinSeconds...Self.autoAdvanceMaxSeconds,
                    step: 1
                )
                .frame(width: 84)
                .controlSize(.small)

                Text("\(autoAdvanceDisplayedSeconds)s")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 36, alignment: .trailing)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.3))
            .clipShape(Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
            }
            .frame(width: 164, alignment: .leading)
            .help("Auto page turn")

            HStack(spacing: 6) {
                Button {
                    autoAdvanceEnabled.toggle()
                } label: {
                    Image(systemName: autoAdvanceEnabled ? "clock.badge.checkmark" : "clock")
                        .imageScale(.medium)
                }
                .buttonStyle(.borderless)
                .help("Toggle auto page turn")

                Menu("\(autoAdvanceDisplayedSeconds)s") {
                    Button("Slower ( +5s )") {
                        autoAdvanceSeconds = min(Self.autoAdvanceMaxSeconds, autoAdvanceSeconds + 5)
                    }
                    Button("Faster ( -5s )") {
                        autoAdvanceSeconds = max(Self.autoAdvanceMinSeconds, autoAdvanceSeconds - 5)
                    }
                }
                .font(.caption.monospacedDigit())
                .menuStyle(.borderlessButton)
                .help("Adjust auto page turn delay")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.quaternary.opacity(0.3))
            .clipShape(Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 1)
            }
            .help("Auto page turn")
        }
    }

    private func loadArchive() async {
        let archiveLoad = archiveLoadOwnership.begin()

        // Auto page turn should always start disabled when opening a new archive.
        autoAdvanceEnabled = false
        pages = []
        image = nil
        imageB = nil
        imagePixelSize = nil
        imageBPixelSize = nil
        errorText = nil
        countdownRemaining = nil
        timerTask?.cancel()
        loadTask?.cancel()
        pageLoadOwnership.invalidate()
        prefetchTask?.cancel()
        stampsTask?.cancel()
        currentStamps = []
        stampedPages = []
        stampsSupported = true
        addStampMode = false

        guard let profile = currentProfile else {
            errorText = "Profile not found"
            return
        }

        do {
            let urls = try await appModel.archives.pageURLs(profile: profile, arcid: route.arcid)
            guard archiveLoadOwnership.performIfCurrent(archiveLoad, {
                pages = urls
                if positionedRoute == route {
                    pageIndex = ReaderNavigation.normalizedIndex(
                        pageIndex,
                        pageCount: urls.count,
                        twoPageSpread: twoPageSpread
                    )
                } else {
                    pageIndex = ReaderNavigation.initialIndex(
                        pageCount: urls.count,
                        twoPageSpread: twoPageSpread,
                        startAtLastPage: route.startAtLastPage
                    )
                    positionedRoute = route
                }
            }) else { return }
            loadCurrentPage()
            reloadStamps()
            restartAutoAdvance()
        } catch {
            if Task.isCancelled || ErrorPresenter.isCancellationLike(error) { return }
            archiveLoadOwnership.performIfCurrent(archiveLoad) {
                errorText = ErrorPresenter.short(error)
            }
        }
    }

    /// Fetches the stamped-pages summary and the stamps for the current page.
    private func reloadStamps() {
        stampsTask?.cancel()
        currentStamps = []

        guard stampsSupported, let profile = currentProfile, !pages.isEmpty else { return }
        let page = pageIndex + 1

        stampsTask = Task {
            do {
                let stamps = try await appModel.archives.stamps(profile: profile, arcid: route.arcid, page: page)
                if Task.isCancelled { return }
                currentStamps = stamps

                let stamped = try await appModel.archives.stampedPages(profile: profile, arcid: route.arcid)
                if Task.isCancelled { return }
                stampedPages = Set(stamped)
            } catch let LANraragiError.httpStatus(code, _) where code == 404 {
                // Older server without the Stamp API; stop asking.
                stampsSupported = false
            } catch {
                // Stamps are non-critical; don't surface transient failures over the page.
            }
        }
    }

    private func commitStampEdit(route editorRoute: StampEditorRoute, content: String) {
        guard let profile = currentProfile else { return }

        Task {
            do {
                switch editorRoute {
                case .new(let page, let x, let y):
                    let position = Stamp.positionString(x: x, y: y)
                    try await appModel.archives.addStamp(
                        profile: profile,
                        arcid: route.arcid,
                        page: page,
                        content: content,
                        position: position
                    )
                    appModel.activity.add(.init(kind: .action, title: "Added stamp", detail: "Page \(page)", component: "Reader"))
                case .edit(let stamp):
                    try await appModel.archives.updateStamp(profile: profile, stampID: stamp.id, content: content)
                    appModel.activity.add(.init(kind: .action, title: "Updated stamp", detail: stamp.id, component: "Reader"))
                }
                reloadStamps()
            } catch {
                appModel.activity.add(.init(kind: .error, title: "Stamp save failed", detail: String(describing: error), component: "Reader"))
            }
        }
    }

    private func removeStamp(_ stamp: Stamp) {
        guard let profile = currentProfile else { return }
        Task {
            do {
                try await appModel.archives.deleteStamp(profile: profile, stampID: stamp.id)
                appModel.activity.add(.init(kind: .action, title: "Deleted stamp", detail: stamp.id, component: "Reader"))
                reloadStamps()
            } catch {
                appModel.activity.add(.init(kind: .error, title: "Stamp delete failed", detail: String(describing: error), component: "Reader"))
            }
        }
    }

    private func loadCurrentPage() {
        loadTask?.cancel()
        pageLoadOwnership.invalidate()
        image = nil
        imageB = nil
        imagePixelSize = nil
        imageBPixelSize = nil
        errorText = nil

        guard let profile = currentProfile else {
            errorText = "Profile not found"
            return
        }
        guard pageIndex >= 0, pageIndex < pages.count else {
            errorText = "Missing page"
            return
        }
        let urlA = pages[pageIndex]
        let idxB = pageIndex + 1
        let urlB = (twoPageSpread && idxB < pages.count) ? pages[idxB] : nil
        let load = pageLoadOwnership.begin()

        loadTask = Task {
            do {
                let bytesA = try await appModel.archives.bytes(profile: profile, url: urlA)
                let decodedA = try await AsyncImageDownsampler.decode(
                    bytesA,
                    maxPixelSize: 2400,
                    metadata: .pixelSize
                )
                guard pageLoadOwnership.performIfCurrent(load, {
                    if let imageA = decodedA.image {
                        self.image = imageA
                        self.imagePixelSize = decodedA.pixelSize
                    } else {
                        self.errorText = "Decode failed"
                    }
                }) else { return }

                if let urlB {
                    let bytesB = try await appModel.archives.bytes(profile: profile, url: urlB)
                    let decodedB = try await AsyncImageDownsampler.decode(
                        bytesB,
                        maxPixelSize: 2400,
                        metadata: .pixelSize
                    )
                    guard pageLoadOwnership.performIfCurrent(load, {
                        self.imageB = decodedB.image
                        self.imageBPixelSize = decodedB.pixelSize
                    }) else { return }
                }

                guard pageLoadOwnership.performIfCurrent(load, {
                    startPrefetch(profile: profile)
                }) else { return }
            } catch {
                if Task.isCancelled || ErrorPresenter.isCancellationLike(error) { return }
                pageLoadOwnership.performIfCurrent(load) {
                    self.errorText = ErrorPresenter.short(error)
                }
            }
        }
    }

    private func startPrefetch(profile: Profile) {
        prefetchTask?.cancel()

        guard !pages.isEmpty else { return }
        let candidates: [Int] = {
            if twoPageSpread {
                return [pageIndex + 2, pageIndex + 3, pageIndex - 1]
            } else {
                return [pageIndex + 1, pageIndex + 2, pageIndex - 1]
            }
        }()
        let indices = candidates.filter { $0 >= 0 && $0 < pages.count }
        if indices.isEmpty { return }

        prefetchTask = Task.detached(priority: .utility) { [pages] in
            await withTaskGroup(of: Void.self) { group in
                // Prefetch is intentionally light: decode a downsampled image and let ArchiveLoader manage bytes.
                for idx in indices.prefix(3) {
                    group.addTask {
                        do {
                            let url = pages[idx]
                            let bytes = try await self.appModel.archives.bytes(profile: profile, url: url)
                            _ = ImageDownsampler.thumbnail(from: bytes, maxPixelSize: 1800)
                        } catch {
                            // Best-effort prefetch; ignore errors.
                        }
                    }
                }
            }
        }
    }

    private func restartAutoAdvance() {
        // Any restart resets the current countdown before scheduling a new one.
        timerTask?.cancel()
        timerTask = nil
        countdownRemaining = nil

        guard ReaderNavigation.shouldRunAutoAdvance(
            enabled: autoAdvanceEnabled,
            pageCount: pages.count,
            isStampEditorOpen: stampEditor != nil
        ) else { return }

        // If we're already at the final page or spread, stop auto-advance.
        guard canGoNext else {
            autoAdvanceEnabled = false
            return
        }

        let seconds = Int(clampedAutoAdvanceSeconds.rounded())
        countdownRemaining = seconds

        timerTask = Task { @MainActor in
            var remaining = seconds
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
                remaining -= 1
                countdownRemaining = remaining
            }

            guard stampEditor == nil else {
                countdownRemaining = nil
                return
            }

            // The page may have changed during the countdown. Recheck the same
            // navigation decision used by every other page-turn input.
            guard canGoNext else {
                autoAdvanceEnabled = false
                countdownRemaining = nil
                return
            }

            performNavigation(.autoAdvance, userInitiated: false)
        }
    }

    private func performNavigation(
        _ input: ReaderNavigationInput,
        userInitiated: Bool
    ) {
        let destination = navigationDestination(for: input, userInitiated: userInitiated)
        if userInitiated {
            restartAutoAdvance()
        }
        switch destination {
        case .page(let index):
            pageIndex = index
        case .archive(let destination):
            appModel.setActiveReader(destination)
        case .boundary:
            if autoAdvanceEnabled,
               ReaderNavigation.shouldStopAutoAdvance(
                   at: destination,
                   userInitiated: userInitiated
               ) {
                autoAdvanceEnabled = false
            }
        }
    }

    private func handleKeyDown(_ event: NSEvent) {
        // Space: next page. Shift-space: previous page.
        // Esc: close.
        switch event.keyCode {
        case 123: // left arrow
            performNavigation(.keyboardLeft, userInitiated: true)
        case 124: // right arrow
            performNavigation(.keyboardRight, userInitiated: true)
        case 49: // space
            performNavigation(
                .space(shifted: event.modifierFlags.contains(.shift)),
                userInitiated: true
            )
        case 53: // escape
            dismiss()
        case 24, 69: // + on some keyboards, numpad +
            increaseZoom()
        case 27, 78: // - on some keyboards, numpad -
            decreaseZoom()
        case 29: // 0
            resetZoom()
        default:
            break
        }
    }

    private func increaseZoom() {
        zoomPercent = min(200, zoomPercent + 10)
    }

    private func decreaseZoom() {
        zoomPercent = max(50, zoomPercent - 10)
    }

    private func resetZoom() {
        zoomPercent = 100
    }

    private func clampAutoAdvanceSecondsIfNeeded() {
        let clamped = clampedAutoAdvanceSeconds
        if clamped != autoAdvanceSeconds {
            autoAdvanceSeconds = clamped
        }
    }

    private func setPageAsCover(pageNumber: Int) {
        guard let profile = currentProfile else { return }
        Task {
            do {
                try await appModel.archives.updateThumbnail(
                    profile: profile, arcid: route.arcid, page: pageNumber)
                await appModel.thumbnails.invalidate(profile: profile, arcid: route.arcid)
                CoverThumbInvalidationStore.shared.invalidate(
                    profileID: profile.id, arcid: route.arcid)
                appModel.activity.add(.init(
                    kind: .action, title: "Cover updated",
                    detail: "Page \(pageNumber)", component: "Reader"))
            } catch {
                appModel.activity.add(.init(
                    kind: .error, title: "Cover update failed",
                    detail: String(describing: error), component: "Reader"))
            }
        }
    }

    private func openInLANraragi() {
        guard
            let profile = currentProfile,
            let url = profile.readerURL(for: route.arcid)
        else { return }
        NSWorkspace.shared.open(url)
        appModel.activity.add(.init(kind: .action, title: "Opened in LANraragi", detail: route.arcid, component: "Reader"))
    }
}

private struct ReaderCanvas: View {
    let image: NSImage?
    let imageB: NSImage?
    let pixelSize: CGSize?
    let pixelSizeB: CGSize?
    let fitMode: ReaderFitMode
    let zoomPercent: Double
    let rtl: Bool
    var stamps: [Stamp] = []
    var addStampMode: Bool = false
    var onAddStamp: ((Double, Double) -> Void)? = nil
    var onSelectStamp: ((Stamp) -> Void)? = nil

    var body: some View {
        GeometryReader { geo in
            let scale = scaleFor(container: geo.size)
            let z = max(0.5, min(2.0, zoomPercent / 100))
            let finalScale = scale * z

            ScrollView([.horizontal, .vertical]) {
                HStack(alignment: .top, spacing: 16) {
                    if rtl, let b = imageB {
                        pageImage(b, px: pixelSizeB, scale: finalScale)
                        primaryPageImage(scale: finalScale)
                    } else {
                        primaryPageImage(scale: finalScale)
                        if let b = imageB {
                            pageImage(b, px: pixelSizeB, scale: finalScale)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(8)
            }
            .scrollIndicators(.hidden)
        }
    }

    /// The current page, with the stamp overlay attached.
    @ViewBuilder
    private func primaryPageImage(scale: CGFloat) -> some View {
        pageImage(image, px: pixelSize, scale: scale)
            .overlay {
                if !stamps.isEmpty || addStampMode {
                    StampOverlay(
                        stamps: stamps,
                        interactive: addStampMode,
                        onTapEmpty: { nx, ny in onAddStamp?(nx, ny) },
                        onTapStamp: { stamp in onSelectStamp?(stamp) }
                    )
                }
            }
    }

    @ViewBuilder
    private func pageImage(_ img: NSImage?, px: CGSize?, scale: CGFloat) -> some View {
        if let img, let px {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .frame(width: px.width * scale, height: px.height * scale)
                .background(Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else if let img {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
        }
    }

    private func scaleFor(container: CGSize) -> CGFloat {
        ReaderCanvasLayout.scale(
            container: container,
            pixelSize: pixelSize,
            pixelSizeB: imageB == nil ? nil : pixelSizeB,
            hasSecondPage: imageB != nil,
            fitMode: fitMode
        )
    }
}

enum ReaderCanvasLayout {
    static let spreadSpacing: CGFloat = 16

    static func scale(
        container: CGSize,
        pixelSize: CGSize?,
        pixelSizeB: CGSize?,
        hasSecondPage: Bool,
        fitMode: ReaderFitMode
    ) -> CGFloat {
        guard let px = pixelSize, px.width > 0, px.height > 0 else { return 1 }
        let availableW = max(1, container.width - 20)
        let availableH = max(1, container.height - 20)

        let secondSize: CGSize?
        if hasSecondPage {
            if let pxB = pixelSizeB, pxB.width > 0, pxB.height > 0 {
                secondSize = pxB
            } else {
                secondSize = px
            }
        } else {
            secondSize = nil
        }

        let totalW = px.width + (secondSize.map { $0.width + spreadSpacing } ?? 0)
        let totalH = max(px.height, secondSize?.height ?? 0)

        switch fitMode {
        case .actualSize:
            return 1
        case .fitWidth:
            return min(10, availableW / max(1, totalW))
        case .fit:
            let wScale = availableW / max(1, totalW)
            let hScale = availableH / max(1, totalH)
            return min(10, min(wScale, hScale))
        }
    }
}

/// Positions stamp markers over the page in normalized (0–100) coordinates.
/// When `interactive`, taps on empty space report a new stamp position and
/// markers become clickable for editing.
private struct StampOverlay: View {
    let stamps: [Stamp]
    let interactive: Bool
    let onTapEmpty: (Double, Double) -> Void
    let onTapStamp: (Stamp) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if interactive {
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture(coordinateSpace: .local) { point in
                            guard geo.size.width > 0, geo.size.height > 0 else { return }
                            let nx = Double(point.x / geo.size.width) * 100
                            let ny = Double(point.y / geo.size.height) * 100
                            onTapEmpty(nx, ny)
                        }
                }

                ForEach(stamps) { stamp in
                    if let pos = stamp.normalizedPoint {
                        marker(for: stamp)
                            .position(
                                x: geo.size.width * CGFloat(pos.x) / 100,
                                y: geo.size.height * CGFloat(pos.y) / 100
                            )
                    }
                }
            }
        }
        .allowsHitTesting(interactive)
    }

    private func marker(for stamp: Stamp) -> some View {
        Button {
            onTapStamp(stamp)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "seal.fill")
                    .imageScale(.small)
                    .foregroundStyle(.yellow)
                if !stamp.content.isEmpty {
                    Text(stamp.content)
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .frame(maxWidth: 160)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background(.black.opacity(0.65))
            .clipShape(Capsule())
            .shadow(color: .black.opacity(0.4), radius: 2, x: 0, y: 1)
        }
        .buttonStyle(.plain)
        .help(stamp.content.isEmpty ? "Stamp" : stamp.content)
    }
}

/// Sheet for entering/editing stamp text.
private struct StampEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let route: ReaderView.StampEditorRoute
    let onSave: (String) -> Void
    let onDelete: () -> Void

    @State private var text: String = ""

    private var isEditing: Bool {
        if case .edit = route { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isEditing ? "Edit Stamp" : "New Stamp")
                .font(.title3.weight(.semibold))

            TextField("Stamp text…", text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...4)
                .frame(minWidth: 320)
                .onSubmit { save() }

            HStack {
                if isEditing {
                    Button("Delete", role: .destructive) {
                        onDelete()
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .onAppear {
            if case .edit(let stamp) = route {
                text = stamp.content
            }
        }
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onSave(trimmed)
        dismiss()
    }
}

private struct ReaderPageSidebar: View {
    @EnvironmentObject private var appModel: AppModel

    let profile: Profile
    let arcid: String
    let pages: [URL]
    let currentIndex: Int
    let stampedPages: Set<Int>  // 1-indexed page numbers
    let onJump: (Int) -> Void
    let onSetCover: (Int) -> Void  // 1-indexed page number

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pages")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(pages.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            Divider()

            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 8) {
                        ForEach(Array(pages.enumerated()), id: \.offset) { idx, url in
                            PageThumbnailCell(
                                profile: profile,
                                url: url,
                                pageNumber: idx + 1,
                                isCurrent: idx == currentIndex,
                                hasStamp: stampedPages.contains(idx + 1),
                                onTap: { onJump(idx) },
                                onSetCover: { onSetCover(idx + 1) }
                            )
                            .id(idx)
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                }
                .scrollIndicators(.visible)
                .onChange(of: currentIndex) { _, newIdx in
                    withAnimation { proxy.scrollTo(newIdx, anchor: .center) }
                }
                .onAppear { proxy.scrollTo(currentIndex, anchor: .center) }
            }
        }
        .frame(width: 130)
        .background(.thinMaterial)
    }
}

private struct PageThumbnailCell: View {
    @EnvironmentObject private var appModel: AppModel

    let profile: Profile
    let url: URL
    let pageNumber: Int
    let isCurrent: Bool
    let hasStamp: Bool
    let onTap: () -> Void
    let onSetCover: () -> Void

    @State private var thumbnail: NSImage?
    @State private var isLoading = true
    @State private var loadOwnership = ImageLoadOwnership()

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .scaledToFit()
                } else if isLoading {
                    Rectangle()
                        .fill(.quaternary.opacity(0.35))
                        .frame(height: 150)
                        .overlay { ProgressView().controlSize(.mini) }
                } else {
                    Rectangle()
                        .fill(.quaternary.opacity(0.35))
                        .frame(height: 150)
                        .overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(width: 110)

            Text("\(pageNumber)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(.black.opacity(0.55))
                .clipShape(Capsule())
                .padding(.bottom, 5)
        }
        .frame(width: 110)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if hasStamp {
                Image(systemName: "seal.fill")
                    .imageScale(.small)
                    .foregroundStyle(.yellow)
                    .padding(3)
                    .background(.black.opacity(0.55))
                    .clipShape(Circle())
                    .padding(4)
                    .help("This page has stamps")
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isCurrent ? Color.accentColor : Color.clear, lineWidth: 2)
        }
        .shadow(color: isCurrent ? Color.accentColor.opacity(0.4) : .clear, radius: 5)
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .contextMenu {
            Button("Set as Cover") { onSetCover() }
        }
        .task(id: url) {
            let load = loadOwnership.begin()
            isLoading = true
            thumbnail = nil
            do {
                let bytes = try await appModel.archives.bytes(profile: profile, url: url)
                let decoded = try await AsyncImageDownsampler.decode(bytes, maxPixelSize: 240)
                guard loadOwnership.performIfCurrent(load, {
                    thumbnail = decoded.image
                }) else { return }
            } catch {
                // placeholder shown on failure
            }
            loadOwnership.performIfCurrent(load) {
                isLoading = false
            }
        }
        .onDisappear {
            loadOwnership.invalidate()
        }
    }
}

private struct KeyDownCatcher: NSViewRepresentable {
    let onKeyDown: (NSEvent) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = CatcherView()
        v.onKeyDown = onKeyDown
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let v = nsView as? CatcherView else { return }
        v.onKeyDown = onKeyDown
    }

    private final class CatcherView: NSView {
        var onKeyDown: ((NSEvent) -> Void)?

        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = self.window else { return }
                if window.firstResponder !== self {
                    window.makeFirstResponder(self)
                }
            }
        }

        override func keyDown(with event: NSEvent) {
            onKeyDown?(event)
        }
    }
}
