import SwiftUI
import TensorBarCore

/// Center column of the Projects page: host picker, browse root, active project bar, favorites, directory tree, recent jobs, and action bar.
struct ProjectsView: View {
    let store: GPUStore
    let projects: ProjectStore
    let searchText: String
    let selectedGPUIDs: Set<String>
    let onNewRun: (ProjectRunDraft) -> Void
    let onViewJobLog: (ServerSnapshot, RemoteJobRecord) -> Void
    let onCopy: (String) -> Void
    let onAddHost: () -> Void

    @State private var rootInput: String = ""
    @State private var rootInputError: String?
    @State private var isSubmittingRoot: Bool = false
    @State private var editingFavorite: FavoriteProject?
    @State private var favoritePathInput: String = ""
    @State private var favoritePathError: String?
    @State private var isRecentJobsExpanded: Bool = true
    @FocusState private var isRootFieldFocused: Bool

    private static let indentWidth: CGFloat = 16

    private var activeSnapshot: ServerSnapshot? {
        guard let id = projects.activeServerID else { return nil }
        return store.snapshots.first { $0.id == id }
    }

    private var runBlockedReason: String? {
        guard let root = projects.projectRoot else { return "Open a project first" }
        if !projects.isProjectDirectoryReadable {
            if projects.node(for: root)?.isLoading == true || projects.isLoadingRoot {
                return "Loading project directory…"
            }
            return "Project directory could not be loaded"
        }
        guard let snapshot = activeSnapshot else { return "Host is not configured" }
        if !snapshot.config.isEnabled { return "Host is disabled" }
        if snapshot.isStale { return "GPU data is outdated; refresh the host before starting a run" }
        if snapshot.lastSample == nil { return "Waiting for the first GPU reading" }
        return nil
    }

    private var validSelectedGPUIndexes: [Int] {
        guard let snapshot = activeSnapshot, !selectedGPUIDs.isEmpty else { return [] }
        return snapshot.gpus
            .filter { selectedGPUIDs.contains($0.cudaDeviceIdentifier) }
            .map(\.index)
            .sorted()
    }

    var body: some View {
        VStack(spacing: 0) {
            if store.servers.isEmpty {
                noHostsView
            } else if projects.activeServer == nil {
                hostPickerView
            } else {
                headerBar
                Divider().overlay(TBColors.subtleBorder)
                ScrollView {
                    VStack(alignment: .leading, spacing: TBSpacing.lg) {
                        if projects.hasUnreadablePreferences {
                            unreadablePreferencesBanner
                        }
                        if !projects.favorites.isEmpty {
                            favoritesSection
                        }
                        treeSection
                        if let root = projects.projectRoot {
                            recentJobsSection(root: root)
                        }
                    }
                    .padding(TBSpacing.lg)
                }
                Divider().overlay(TBColors.subtleBorder)
                bottomActionBar
            }
        }
        .background(TBColors.background)
        .onAppear(perform: syncRootInput)
        .onChange(of: projects.treeRootPath) { _, _ in syncRootInput() }
        .onChange(of: projects.activeServerID) { _, _ in
            rootInputError = nil
            syncRootInput()
        }
        .sheet(item: $editingFavorite) { favorite in
            editFavoriteSheet(favorite)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            HStack(spacing: TBSpacing.sm) {
                Text("Projects")
                    .font(TBTypography.windowTitle)
                    .foregroundStyle(TBColors.textPrimary)

                Spacer(minLength: TBSpacing.sm)

                Picker("Host", selection: hostBinding) {
                    ForEach(store.servers) { server in
                        Text(server.displayName).tag(Optional(server.id))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .help("Host whose files are shown")
            }

            HStack(spacing: TBSpacing.xs) {
                Image(systemName: "folder")
                    .font(.system(size: 11))
                    .foregroundStyle(TBColors.textTertiary)
                TextField("Browse root, e.g. ~/projects", text: $rootInput)
                    .textFieldStyle(.roundedBorder)
                    .font(TBTypography.monoCode)
                    .focused($isRootFieldFocused)
                    .onSubmit(submitRoot)
                    .disabled(isSubmittingRoot)
                    .onChange(of: rootInput) { _, _ in rootInputError = nil }

                if isSubmittingRoot {
                    ProgressView().controlSize(.small)
                }

                Button {
                    rootInput = ProjectStore.homeRootInput
                    Task {
                        isSubmittingRoot = true
                        let error = await projects.resetRootToHome()
                        isSubmittingRoot = false
                        rootInputError = error?.localizedDescription
                    }
                } label: {
                    Image(systemName: "house")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Browse from the remote home directory")
                .disabled(isSubmittingRoot)

                Button {
                    projects.refresh()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Refresh the current directory (⌘R)")
            }

            if let rootInputError {
                Label(rootInputError, systemImage: "exclamationmark.triangle.fill")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.critical)
            }

            activationErrorBanner

            if let temporary = projects.temporaryRootPath {
                HStack(spacing: TBSpacing.xs) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(TBColors.warning)
                    Text("Showing favorite \(RemotePath.display(temporary, home: projects.homePath)) outside the browse root.")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: TBSpacing.xs)
                    Button("Back to Browse Root") {
                        projects.returnToBrowseRoot()
                    }
                    .buttonStyle(.link)
                    .font(TBTypography.caption)
                }
            }

            if let root = projects.projectRoot {
                activeProjectBanner(root: root)
            }
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.md)
        .background(TBColors.surface.opacity(0.6))
    }

    private func activeProjectBanner(root: String) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.xs) {
            HStack(spacing: TBSpacing.xs) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(TBColors.accent)
                Text(RemotePath.lastComponent(root))
                    .font(TBTypography.cardTitle)
                    .foregroundStyle(TBColors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                tagChips(projects.tags(for: root))

                Spacer(minLength: TBSpacing.xs)

                if let entry = projects.selectedScriptPath, let relative = RemotePath.relative(entry, to: root) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .font(.system(size: 9))
                            .foregroundStyle(TBColors.available)
                        Text(relative)
                            .font(TBTypography.monoCode)
                            .foregroundStyle(TBColors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(TBColors.available.opacity(0.12), in: Capsule())
                } else if let trainPath = projects.projectTrainEntryPath {
                    Button {
                        projects.select(path: trainPath, kind: .file)
                    } label: {
                        Label("Use train.py", systemImage: "chevron.left.forwardslash.chevron.right")
                            .font(TBTypography.micro)
                    }
                    .buttonStyle(.link)
                }

                favoriteButton(root)

                Button {
                    onCopy(root)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11))
                        .foregroundStyle(TBColors.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Copy project absolute path")

                Button {
                    projects.closeProject()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(TBColors.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Close project (stop using this folder as the run directory)")
            }

            HStack(spacing: TBSpacing.sm) {
                Text(root)
                    .font(TBTypography.monoCode)
                    .foregroundStyle(TBColors.textTertiary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm)
        .background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous)
                .stroke(TBColors.accent.opacity(0.35), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var activationErrorBanner: some View {
        if let message = projects.activationError {
            HStack(alignment: .firstTextBaseline, spacing: TBSpacing.sm) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.critical)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: TBSpacing.xs)
                Button("Sync Hosts") {
                    projects.retryActivation(servers: store.servers)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private var hostBinding: Binding<UUID?> {
        Binding(
            get: { projects.activeServerID },
            set: { id in
                if let id { projects.activate(serverID: id) }
            }
        )
    }

    private func syncRootInput() {
        guard !isRootFieldFocused || rootInput.isEmpty else { return }
        if let root = projects.temporaryRootPath == nil ? projects.treeRootPath : nil {
            rootInput = RemotePath.display(root, home: projects.homePath)
        } else if projects.temporaryRootPath == nil {
            rootInput = projects.savedRootPath.map { RemotePath.display($0, home: projects.homePath) } ?? ProjectStore.homeRootInput
        }
    }

    private func submitRoot() {
        let input = rootInput
        Task {
            isSubmittingRoot = true
            let error = await projects.changeRoot(to: input)
            isSubmittingRoot = false
            if let error {
                rootInputError = error.localizedDescription
            } else {
                rootInputError = nil
                isRootFieldFocused = false
                syncRootInput()
            }
        }
    }

    // MARK: - Empty states

    private var noHostsView: some View {
        VStack(spacing: TBSpacing.md) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 28))
                .foregroundStyle(TBColors.textTertiary)
            Text("No SSH hosts yet")
                .font(TBTypography.cardTitle)
                .foregroundStyle(TBColors.textPrimary)
            Text("Add a host to browse its projects and start runs.")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
            Button("Add Host", action: onAddHost)
                .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hostPickerView: some View {
        VStack(alignment: .leading, spacing: TBSpacing.md) {
            Text("Projects")
                .font(TBTypography.windowTitle)
                .foregroundStyle(TBColors.textPrimary)
            Text("Choose a host to browse.")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
            activationErrorBanner
            VStack(spacing: 0) {
                ForEach(Array(store.servers.enumerated()), id: \.element.id) { index, server in
                    if index > 0 { Divider().overlay(TBColors.subtleBorder) }
                    Button {
                        projects.activate(serverID: server.id)
                    } label: {
                        HStack {
                            Image(systemName: "server.rack")
                                .foregroundStyle(TBColors.accent)
                            Text(server.displayName)
                                .font(TBTypography.body)
                                .foregroundStyle(TBColors.textPrimary)
                            Text(server.sshHost)
                                .font(TBTypography.caption)
                                .foregroundStyle(TBColors.textTertiary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(TBColors.textTertiary)
                        }
                        .padding(.horizontal, TBSpacing.md)
                        .padding(.vertical, TBSpacing.sm)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .projectCard()
            Spacer()
        }
        .padding(TBSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var unreadablePreferencesBanner: some View {
        HStack(spacing: TBSpacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(TBColors.warning)
            Text("Saved project settings could not be read. New favorites will not be saved until you reset them.")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Button("Reset") { projects.resetPreferences() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(TBSpacing.md)
        .background(TBColors.warning.opacity(0.10), in: RoundedRectangle(cornerRadius: TBSpacing.controlRadius, style: .continuous))
    }

    // MARK: - Favorites

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            sectionTitle("FAVORITES")
            VStack(spacing: 0) {
                ForEach(Array(projects.favorites.enumerated()), id: \.element.id) { index, favorite in
                    if index > 0 { Divider().overlay(TBColors.subtleBorder) }
                    favoriteRow(favorite)
                }
            }
            .projectCard()
        }
    }

    private func favoriteRow(_ favorite: FavoriteProject) -> some View {
        let isInvalid = projects.invalidFavoritePaths.contains(favorite.path)
        let isOpen = projects.projectRoot == favorite.path
        return HStack(spacing: TBSpacing.sm) {
            Image(systemName: isInvalid ? "exclamationmark.triangle.fill" : "star.fill")
                .font(.system(size: 11))
                .foregroundStyle(isInvalid ? TBColors.critical : TBColors.warning)
            VStack(alignment: .leading, spacing: 1) {
                Text(favorite.title)
                    .font(TBTypography.label)
                    .foregroundStyle(TBColors.textPrimary)
                Text(isInvalid ? "Path unavailable · \(favorite.path)" : RemotePath.display(favorite.path, home: projects.homePath))
                    .font(TBTypography.micro)
                    .foregroundStyle(isInvalid ? TBColors.critical : TBColors.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: TBSpacing.sm)
            if isOpen {
                Text("Open")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(TBColors.accent.opacity(0.14), in: Capsule())
            }
            if isInvalid {
                Button("Edit Path") { beginEditing(favorite) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button("Remove") { projects.removeFavorite(favorite.path) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, TBSpacing.md)
        .padding(.vertical, TBSpacing.sm)
        .background(isOpen ? TBColors.surfaceSelected : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { projects.openFavorite(favorite) }
        .contextMenu {
            Button("Open as Project") { projects.openFavorite(favorite) }
            Button("Copy Absolute Path") { onCopy(favorite.path) }
            Button("Edit Path…") { beginEditing(favorite) }
            Divider()
            Button("Remove from Favorites") { projects.removeFavorite(favorite.path) }
        }
    }

    private func beginEditing(_ favorite: FavoriteProject) {
        favoritePathInput = favorite.path
        favoritePathError = nil
        editingFavorite = favorite
    }

    private func editFavoriteSheet(_ favorite: FavoriteProject) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.md) {
            Text("Edit Favorite Path")
                .font(TBTypography.sectionTitle)
            Text("The new path is checked on \(projects.activeServer?.displayName ?? "the host") before the favorite is updated.")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.textSecondary)
            TextField("~/projects/my-exp", text: $favoritePathInput)
                .textFieldStyle(.roundedBorder)
                .font(TBTypography.monoCode)
            if let favoritePathError {
                Text(favoritePathError)
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.critical)
            }
            HStack {
                Spacer()
                Button("Cancel") { editingFavorite = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    let input = favoritePathInput
                    Task {
                        if let error = await projects.updateFavoritePath(from: favorite.path, to: input) {
                            favoritePathError = error.localizedDescription
                        } else {
                            editingFavorite = nil
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(TBSpacing.xl)
        .frame(width: 440)
    }

    // MARK: - Tree

    @ViewBuilder
    private var treeSection: some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            HStack {
                sectionTitle(isFiltering ? "MATCHING LOADED FILES" : "FILES")
                Spacer()
                if projects.isLoadingRoot {
                    ProgressView().controlSize(.mini)
                }
            }

            if let root = projects.treeRootPath {
                let rows = projects.rows(filter: searchText)
                VStack(spacing: 0) {
                    rootRow(root)
                    if isFiltering && rows.isEmpty {
                        messageRow("No loaded file matches “\(searchText)”.", depth: 1)
                    }
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            treeRow(row)
                        }
                    }
                }
                .padding(.vertical, TBSpacing.xs)
                .projectCard()
            } else if let error = projects.rootError {
                rootErrorView(error)
            } else {
                HStack(spacing: TBSpacing.sm) {
                    ProgressView().controlSize(.small)
                    Text("Reading \(projects.activeServer?.sshHost ?? "host") via SSH…")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(TBSpacing.md)
                .projectCard()
            }
        }
    }

    private var isFiltering: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func rootErrorView(_ error: RemoteWorkspaceError) -> some View {
        VStack(alignment: .leading, spacing: TBSpacing.sm) {
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill")
                .font(TBTypography.caption)
                .foregroundStyle(TBColors.critical)
            HStack {
                Button("Retry") { projects.refresh() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                if projects.temporaryRootPath != nil {
                    Button("Back to Browse Root") { projects.returnToBrowseRoot() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(TBSpacing.md)
        .background(TBColors.critical.opacity(0.08), in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
    }

    private func rootRow(_ root: String) -> some View {
        let isSelected = projects.selectedPath == root
        let isProject = projects.projectRoot == root
        return HStack(spacing: TBSpacing.xs) {
            Image(systemName: "folder.fill")
                .font(.system(size: 12))
                .foregroundStyle(TBColors.accent)
                .frame(width: 16)
            Text(RemotePath.display(root, home: projects.homePath))
                .font(TBTypography.label)
                .foregroundStyle(TBColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            tagChips(projects.tags(for: root))
            Spacer(minLength: TBSpacing.xs)
            if isProject { projectBadge }
            favoriteButton(root)
        }
        .padding(.horizontal, TBSpacing.sm)
        .padding(.vertical, 5)
        .background(isSelected ? TBColors.surfaceSelected : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            projects.openProject(root)
        }
        .simultaneousGesture(TapGesture().onEnded {
            projects.select(path: root, kind: .directory)
        })
        .contextMenu { directoryMenu(path: root, isExpanded: true) }
    }

    @ViewBuilder
    private func treeRow(_ row: ProjectTreeRow) -> some View {
        let depth = row.depth + 1
        switch row.content {
        case .entry(let entry, let isExpanded):
            entryRow(entry, depth: depth, isExpanded: isExpanded)
        case .loading:
            HStack(spacing: TBSpacing.xs) {
                ProgressView().controlSize(.mini)
                Text("Loading…")
                    .font(TBTypography.caption)
                    .foregroundStyle(TBColors.textTertiary)
                Spacer()
            }
            .padding(.leading, indent(depth) + 22)
            .padding(.vertical, 4)
        case .loadMore(let isLoading):
            HStack(spacing: TBSpacing.xs) {
                if isLoading {
                    ProgressView().controlSize(.mini)
                }
                Button(isLoading ? "Loading more…" : "Load more") {
                    projects.loadMore(row.parentPath)
                }
                .buttonStyle(.link)
                .font(TBTypography.caption)
                .disabled(isLoading)
                Spacer()
            }
            .padding(.leading, indent(depth) + 22)
            .padding(.vertical, 4)
        case .empty:
            messageRow("Empty folder", depth: depth)
        case .skipped(let count):
            messageRow("\(count) item\(count == 1 ? "" : "s") with unsupported names hidden", depth: depth)
        case .error(let error, let hasStaleEntries):
            HStack(spacing: TBSpacing.xs) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(hasStaleEntries ? TBColors.warning : TBColors.critical)
                Text(hasStaleEntries ? "Outdated · \(error.localizedDescription)" : error.localizedDescription)
                    .font(TBTypography.caption)
                    .foregroundStyle(hasStaleEntries ? TBColors.warning : TBColors.critical)
                    .lineLimit(2)
                Button("Retry") { projects.reload(row.parentPath) }
                    .buttonStyle(.link)
                    .font(TBTypography.caption)
                Spacer()
            }
            .padding(.leading, indent(depth) + 22)
            .padding(.trailing, TBSpacing.sm)
            .padding(.vertical, 4)
        }
    }

    private func entryRow(_ entry: DirectoryEntry, depth: Int, isExpanded: Bool) -> some View {
        let isSelected = projects.selectedPath == entry.path
        let isProject = projects.projectRoot == entry.path
        return HStack(spacing: TBSpacing.xs) {
            Group {
                if entry.kind == .directory {
                    Button {
                        projects.toggleExpanded(entry.path)
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(TBColors.textTertiary)
                            .frame(width: 14, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isFiltering)
                } else {
                    Color.clear.frame(width: 14, height: 14)
                }
            }

            Image(systemName: icon(for: entry))
                .font(.system(size: 12))
                .foregroundStyle(iconColor(for: entry))
                .frame(width: 16)

            Text(entry.name)
                .font(TBTypography.body)
                .foregroundStyle(entry.kind == .other ? TBColors.textTertiary : TBColors.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            if entry.kind == .symlink {
                Text("link")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
            }

            tagChips(entry.tags)

            if entry.probeState == .unchecked {
                Text("Not checked")
                    .font(TBTypography.micro)
                    .foregroundStyle(TBColors.textTertiary)
                    .help("Project markers were not checked for this folder")
            }

            Spacer(minLength: TBSpacing.xs)

            if isProject { projectBadge }
            if entry.kind == .directory {
                favoriteButton(entry.path)
            }
        }
        .padding(.leading, indent(depth))
        .padding(.trailing, TBSpacing.sm)
        .padding(.vertical, 4)
        .background(isSelected ? TBColors.surfaceSelected : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if entry.kind == .directory {
                projects.openProject(entry.path)
                if !isExpanded {
                    projects.toggleExpanded(entry.path)
                }
            }
        }
        .simultaneousGesture(TapGesture().onEnded {
            projects.select(path: entry.path, kind: entry.kind)
        })
        .contextMenu {
            if entry.kind == .directory {
                directoryMenu(path: entry.path, isExpanded: isExpanded)
            } else {
                Button("Copy Absolute Path") { onCopy(entry.path) }
            }
        }
    }

    @ViewBuilder
    private func directoryMenu(path: String, isExpanded: Bool) -> some View {
        Button("Open as Project") {
            projects.select(path: path, kind: .directory)
            projects.openProject(path)
        }
        Button(projects.isFavorite(path) ? "Remove from Favorites" : "Add to Favorites") {
            projects.toggleFavorite(path)
        }
        Button("Copy Absolute Path") { onCopy(path) }
        if isExpanded {
            Divider()
            Button("Refresh Folder") { projects.reload(path) }
        }
    }

    private func favoriteButton(_ path: String) -> some View {
        let isFavorite = projects.isFavorite(path)
        return Button {
            projects.toggleFavorite(path)
        } label: {
            Image(systemName: isFavorite ? "star.fill" : "star")
                .font(.system(size: 11))
                .foregroundStyle(isFavorite ? TBColors.warning : TBColors.textTertiary)
        }
        .buttonStyle(.plain)
        .help(isFavorite ? "Remove from favorites" : "Add to favorites")
    }

    private var projectBadge: some View {
        Text("Project")
            .font(TBTypography.micro)
            .foregroundStyle(TBColors.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(TBColors.accent.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func tagChips(_ tags: [ProjectTag]) -> some View {
        if !tags.isEmpty {
            HStack(spacing: 3) {
                ForEach(tags, id: \.self) { tag in
                    ProjectTagChip(tag: tag)
                }
            }
        }
    }

    private func messageRow(_ text: String, depth: Int) -> some View {
        Text(text)
            .font(TBTypography.caption)
            .foregroundStyle(TBColors.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, indent(depth) + 22)
            .padding(.vertical, 4)
    }

    private func indent(_ depth: Int) -> CGFloat {
        TBSpacing.sm + CGFloat(depth) * Self.indentWidth
    }

    private func icon(for entry: DirectoryEntry) -> String {
        switch entry.kind {
        case .directory: return "folder.fill"
        case .symlink: return entry.pointsToDirectory ? "folder.badge.questionmark" : "arrow.turn.up.right"
        case .other: return "questionmark.square.dashed"
        case .file:
            if entry.isPythonFile { return "chevron.left.forwardslash.chevron.right" }
            return "doc"
        }
    }

    private func iconColor(for entry: DirectoryEntry) -> Color {
        switch entry.kind {
        case .directory: return TBColors.accent
        case .file: return entry.isPythonFile ? TBColors.available : TBColors.textSecondary
        case .symlink, .other: return TBColors.textTertiary
        }
    }

    // MARK: - Recent Jobs (Collapsible)

    private func recentJobsSection(root: String) -> some View {
        let jobs = projects.activeServerID.map { store.jobs(for: $0, workingDirectory: root) } ?? []
        return DisclosureGroup(isExpanded: $isRecentJobsExpanded) {
            VStack(spacing: 0) {
                if jobs.isEmpty {
                    Text("No runs from this folder yet.")
                        .font(TBTypography.caption)
                        .foregroundStyle(TBColors.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(TBSpacing.md)
                } else {
                    ForEach(Array(jobs.prefix(10).enumerated()), id: \.element.id) { index, job in
                        if index > 0 { Divider().overlay(TBColors.subtleBorder) }
                        jobRow(job)
                    }
                }
            }
            .projectCard()
            .padding(.top, TBSpacing.xs)
        } label: {
            HStack(spacing: TBSpacing.xs) {
                sectionTitle("RECENT JOBS")
                if !jobs.isEmpty {
                    Text("\(jobs.count)")
                        .font(TBTypography.micro.monospacedDigit())
                        .foregroundStyle(TBColors.textTertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(TBColors.surface, in: Capsule())
                        .overlay(Capsule().stroke(TBColors.border, lineWidth: 1))
                }
            }
        }
    }

    private func jobRow(_ job: RemoteJobRecord) -> some View {
        let status = activeSnapshot.map { job.status(in: $0) } ?? .unknown
        return Button {
            if let snapshot = activeSnapshot { onViewJobLog(snapshot, job) }
        } label: {
            HStack(spacing: TBSpacing.sm) {
                Circle()
                    .fill(statusColor(status))
                    .frame(width: 7, height: 7)
                VStack(alignment: .leading, spacing: 1) {
                    Text(job.name)
                        .font(TBTypography.label)
                        .foregroundStyle(TBColors.textPrimary)
                        .lineLimit(1)
                    Text("\(status.label) · \(QuickSSHLauncher.relativeTimeString(from: job.startedAt))")
                        .font(TBTypography.micro)
                        .foregroundStyle(TBColors.textTertiary)
                }
                Spacer(minLength: TBSpacing.xs)
                Image(systemName: "doc.text")
                    .font(.system(size: 11))
                    .foregroundStyle(TBColors.accent)
            }
            .padding(.horizontal, TBSpacing.md)
            .padding(.vertical, TBSpacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Open log")
    }

    private func statusColor(_ status: RemoteJobStatus) -> Color {
        switch status {
        case .running, .succeeded: return TBColors.available
        case .failed: return TBColors.critical
        case .launching, .unconfirmed, .interrupted, .unknown: return TBColors.warning
        }
    }

    // MARK: - Bottom Selection & Action Bar

    private var bottomActionBar: some View {
        VStack(alignment: .leading, spacing: TBSpacing.xs) {
            if let path = projects.selectedPath {
                selectedFileStrip(path: path)
            }

            HStack(spacing: TBSpacing.sm) {
                if let server = projects.activeServer {
                    Button {
                        QuickSSHLauncher.openTerminalSSH(for: server)
                    } label: {
                        Label("Open Terminal", systemImage: "terminal")
                            .font(TBTypography.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(QuickSSHLauncher.sshCommand(for: server) == nil)
                    .help("Open SSH terminal on \(server.displayName)")
                }

                Spacer(minLength: TBSpacing.sm)

                if let selectedPath = projects.selectedPath,
                   projects.selection?.selectedKind == .directory,
                   selectedPath != projects.projectRoot {
                    Button {
                        projects.openProject(selectedPath)
                    } label: {
                        Label("Open as Project", systemImage: "folder.badge.gearshape")
                            .font(TBTypography.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Button {
                    if let draft = projects.makeRunDraft() {
                        onNewRun(draft)
                    }
                } label: {
                    Label(newRunButtonTitle, systemImage: "play.fill")
                        .font(TBTypography.caption)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(runBlockedReason != nil)
                .help(runBlockedReason ?? "Start a background run from \(projects.projectRoot ?? "")")
            }
        }
        .padding(.horizontal, TBSpacing.lg)
        .padding(.vertical, TBSpacing.sm + 2)
        .background(TBColors.surface.opacity(0.6))
    }

    private var newRunButtonTitle: String {
        let gpus = validSelectedGPUIndexes
        if gpus.isEmpty {
            return "New Run"
        }
        let ids = gpus.map(String.init).joined(separator: ",")
        return "New Run (GPU \(ids))"
    }

    private func selectedFileStrip(path: String) -> some View {
        let kind = projects.selection?.selectedKind
        return HStack(spacing: TBSpacing.xs) {
            Image(systemName: kind == .directory ? "folder" : "doc")
                .font(.system(size: 10))
                .foregroundStyle(TBColors.textTertiary)
            Text(RemotePath.display(path, home: projects.homePath))
                .font(TBTypography.monoCode)
                .foregroundStyle(TBColors.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if projects.selectionIsOutsideProject {
                Label(
                    projects.projectRoot == nil ? "Open a project to run" : "Outside open project",
                    systemImage: "info.circle"
                )
                .font(TBTypography.micro)
                .foregroundStyle(TBColors.warning)
                .lineLimit(1)
            }

            Spacer(minLength: TBSpacing.xs)

            Button {
                onCopy(path)
            } label: {
                Image(systemName: "doc.on.doc")
                    .font(.system(size: 10))
                    .foregroundStyle(TBColors.textTertiary)
            }
            .buttonStyle(.plain)
            .help("Copy absolute path")
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(TBTypography.micro)
            .foregroundStyle(TBColors.textTertiary)
    }
}

struct ProjectTagChip: View {
    let tag: ProjectTag

    var body: some View {
        Text(tag.label)
            .font(TBTypography.micro)
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var color: Color {
        switch tag {
        case .git: return TBColors.warning
        case .python: return TBColors.available
        case .conda: return TBColors.vram
        case .trainEntry: return TBColors.accent
        }
    }
}

extension View {
    func projectCard() -> some View {
        background(TBColors.surface, in: RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TBSpacing.cardRadius, style: .continuous)
                    .stroke(TBColors.border, lineWidth: 1)
            )
    }
}
