import AppKit
import SwiftUI

@MainActor
struct RestoreContents: View {
    @ObservedObject var model: AppModel
    let run: BackupRun
    let availableRuns: [BackupRun]
    let selectRun: (UUID) -> Void
    let openDestinations: () -> Void
    let reveal: (() -> Void)?
    let restore: ([RestoreItem]) -> Void

    @State private var search: String
    @State private var kind: BrowserFileKind
    @State private var sourceID: String?
    @State private var album: String?
    @State private var filterByDate: Bool
    @State private var periodStart: Date
    @State private var periodEnd: Date
    @State private var includeSystemFiles = false
    @State private var selection: Set<String> = []
    @State private var expandedPhotos: Set<String> = []
    @State private var catalog = RestoreCatalog(items: [])
    @State private var loaded: LoadKey?
    @State private var reload = 0

    init(model: AppModel, run: BackupRun, availableRuns: [BackupRun], context: BackupRestoreContext?,
         selectRun: @escaping (UUID) -> Void, openDestinations: @escaping () -> Void,
         reveal: (() -> Void)?, restore: @escaping ([RestoreItem]) -> Void) {
        self.model = model
        self.run = run
        self.availableRuns = availableRuns
        self.selectRun = selectRun
        self.openDestinations = openDestinations
        self.reveal = reveal
        self.restore = restore
        let end = context?.content.end ?? Date()
        let start = context?.content.start ?? Calendar.current.date(byAdding: .year, value: -1, to: end) ?? end
        _search = State(initialValue: context?.search ?? "")
        _kind = State(initialValue: context?.kind ?? .all)
        _sourceID = State(initialValue: context?.sourceID)
        _album = State(initialValue: context?.content.album)
        _filterByDate = State(initialValue: context?.content.start != nil || context?.content.end != nil)
        _periodStart = State(initialValue: start)
        _periodEnd = State(initialValue: max(start, end))
    }

    private struct LoadKey: Equatable {
        let runID: UUID
        let reload: Int
    }

    private var locale: Locale { Locale(identifier: model.isFrench ? "fr_FR" : "en_US") }
    private var loadKey: LoadKey { LoadKey(runID: run.id, reload: reload) }
    private var isLoading: Bool { loaded != loadKey }
    private var query: RestoreCatalogQuery {
        RestoreCatalogQuery(search: search.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, sourceID: sourceID,
                            content: BackupContentFilter(album: album, start: filterByDate ? periodStart : nil,
                                                        end: filterByDate ? periodEnd : nil),
                            includeSystemFiles: includeSystemFiles)
    }

    var body: some View {
        let rows = isLoading ? [] : catalog.results(query)
        let visibleItems = rows.flatMap(\.items)
        let selectedItems = visibleItems.filter { selection.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    versionPicker.frame(minWidth: 250)
                    searchField.frame(minWidth: 200)
                }
                VStack(alignment: .leading, spacing: 10) {
                    versionPicker
                    searchField
                }
            }
            if isLoading {
                ProgressView(t("Chargement de la sauvegarde…", "Loading Backup…"))
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else if catalog.items.isEmpty {
                emptyState(icon: "externaldrive.badge.questionmark",
                           title: t("Aucun fichier disponible dans cette copie", "No Files Available in This Backup"),
                           detail: t("Vérifiez que la destination est accessible, puis rechargez la copie.",
                                     "Check that the destination is available, then reload the backup.")) {
                    Button(t("Voir les destinations", "Open Destinations"), action: openDestinations)
                    Button(t("Recharger la copie", "Reload Backup")) { reload += 1 }
                }
            } else {
                filters
                if rows.isEmpty {
                    emptyState(icon: "magnifyingglass", title: t("Aucun résultat", "No Results"),
                               detail: t("Essayez un autre terme ou affichez tous les éléments de cette copie.",
                                         "Try another search term or show all items in this backup.")) {
                        Button(t("Effacer les filtres", "Clear Filters"), action: clearFilters)
                            .accessibilityIdentifier("restoreClearFilters")
                    }
                } else {
                    resultsHeader(rows: rows.count, items: visibleItems)
                    catalogList(rows, items: visibleItems)
                    selectionFooter(selectedItems)
                }
            }
        }
        .task(id: loadKey) {
            let requested = loadKey
            let items = await model.browserItems(for: run, includesPhotoPresentation: true)
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) { RestoreCatalog(items: items) }
            let index = await withTaskCancellationHandler(operation: { await work.value }, onCancel: { work.cancel() })
            guard !Task.isCancelled, requested == loadKey else { return }
            catalog = index
            if let sourceID, !catalog.sources.contains(where: { $0.id == sourceID }) { self.sourceID = nil }
            if let album, !catalog.albums.contains(album) { self.album = nil }
            loaded = requested
        }
        .onChange(of: run.id) { _, _ in
            selection.removeAll()
            expandedPhotos.removeAll()
        }
    }

    private var versionPicker: some View {
        Picker(t("Version", "Version"), selection: Binding(get: { run.id }, set: { id in
            sourceID = nil
            album = nil
            selectRun(id)
        })) {
            ForEach(availableRuns) { backup in
                Text(versionTitle(backup)).lineLimit(1).tag(backup.id)
            }
        }
        .accessibilityLabel(t("Version de sauvegarde", "Backup Version"))
        .help(versionTitle(run))
    }

    private var searchField: some View {
        TextField(t("Rechercher un fichier, une photo ou un dossier…", "Search Files, Photos or Folders…"), text: $search)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("restoreSearch")
    }

    private var filters: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { sourcePicker; typePicker; systemFiles }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) { sourcePicker; typePicker }
                    systemFiles
                }
            }
            BackupContentFilterControls(french: model.isFrench, albums: catalog.albums, album: $album,
                                        filterByDate: $filterByDate, periodStart: $periodStart, periodEnd: $periodEnd)
            if kind == .directories {
                Text(t("Le filtre Dossiers restaure la structure. Choisissez Tous les éléments pour inclure les fichiers.",
                       "The Folders filter restores the folder structure. Choose All Items to include files."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var sourcePicker: some View {
        Picker(t("Source", "Source"), selection: $sourceID) {
            Text(t("Toutes les sources", "All Sources")).tag(String?.none)
            ForEach(catalog.sources) { source in
                Text(source.name).lineLimit(1).tag(Optional(source.id))
            }
        }
        .frame(maxWidth: 250)
        .accessibilityIdentifier("restoreSource")
    }

    private var typePicker: some View {
        Picker(t("Type", "Type"), selection: $kind) {
            ForEach(BrowserFileKind.allCases) { type in
                Text(type.title(french: model.isFrench)).tag(type)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("restoreFileKind")
    }

    private var systemFiles: some View {
        Menu {
            Toggle(t("Inclure les fichiers système", "Include System Files"), isOn: $includeSystemFiles)
        } label: {
            Label(t("Options d’affichage", "View Options"), systemImage: "ellipsis.circle")
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func resultsHeader(rows: Int, items: [RestoreItem]) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                resultCount(rows)
                Spacer()
                listActions(items)
            }
            VStack(alignment: .leading, spacing: 7) {
                resultCount(rows)
                listActions(items)
            }
        }
        .font(.callout)
    }

    private func resultCount(_ count: Int) -> some View {
        let number = count.formatted(.number.locale(locale))
        return Text(count == 1 ? t("1 résultat", "1 result") : t("\(number) résultats", "\(number) results"))
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private func listActions(_ items: [RestoreItem]) -> some View {
        HStack(spacing: 8) {
            if let reveal { Button(t("Ouvrir dans le Finder", "Open in Finder"), systemImage: "folder", action: reveal) }
            Button(t("Tout sélectionner", "Select All")) { selection.formUnion(items.map(\.id)) }
            if !selection.isEmpty {
                Button(t("Désélectionner", "Deselect All")) { selection.removeAll() }
            }
        }
    }

    private func catalogList(_ rows: [RestoreCatalogRow], items: [RestoreItem]) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    if row.isPhoto {
                        photoRow(row)
                    } else if let item = row.items.first {
                        fileRow(item, selectionIDs: RestoreCatalog.selectionIDs(for: item, visibleItems: items))
                    }
                    Divider()
                }
            }
        }
        .frame(minHeight: 220, idealHeight: 360, maxHeight: 480)
        .accessibilityIdentifier("restoreItems")
    }

    private func photoRow(_ row: RestoreCatalogRow) -> some View {
        let media = row.media
        let category = media.map(BrowserFileKind.category(for:))
        let fallback = category == .videos ? t("Vidéo", "Video") : t("Photo", "Photo")
        let title = row.photoName ?? fallback + " · " + String(row.id.suffix(6))
        let source = row.items.first?.sourceName ?? ""
        let date = row.captureDate?.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
        let ids = row.items.map(\.id)
        let checked = ids.filter(selection.contains).count
        let subtitle = [source, date].compactMap { $0 }.joined(separator: " · ")
        let expanded = expandedPhotos.contains(row.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Toggle(isOn: selected(ids)) {
                    HStack(spacing: 9) {
                        RestoreThumbnail(model: model, run: run, item: media)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title).lineLimit(1).truncationMode(.middle)
                            Text(subtitle).font(.caption).foregroundStyle(.secondary)
                            if checked > 0 && checked < ids.count {
                                Text(t("\(checked) sur \(ids.count) sélectionnés", "\(checked) of \(ids.count) selected"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .toggleStyle(.checkbox)
                Spacer(minLength: 8)
                Button {
                    if expanded { expandedPhotos.remove(row.id) } else { expandedPhotos.insert(row.id) }
                } label: {
                    Label(t("Détails", "Details"), systemImage: expanded ? "chevron.down" : "chevron.right")
                        .fixedSize()
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(t("Détails de \(title)", "Details for \(title)"))
                .accessibilityValue(expanded ? t("Dépliés", "Expanded") : t("Repliés", "Collapsed"))
                .accessibilityIdentifier("restorePhotoDetails")
                if let media { previewButton(media, title: title) }
            }
            .padding(.vertical, 7)
            if expanded {
                ForEach(row.items) { item in
                    Divider()
                    fileRow(item, variant: item.photoVariant.title(french: model.isFrench))
                }
                .padding(.leading, 25)
            }
        }
    }

    private func fileRow(_ item: RestoreItem, variant: String? = nil, selectionIDs: [String]? = nil) -> some View {
        let title = variant ?? item.browserName
        let folder = (item.path as NSString).deletingLastPathComponent
        let ids = selectionIDs ?? [item.id]
        let checked = ids.filter(selection.contains).count
        return HStack(spacing: 10) {
            Toggle(isOn: selected(ids)) {
                HStack(spacing: 7) {
                    Image(systemName: BrowserFileKind.symbol(for: item))
                        .foregroundStyle(.secondary)
                        .frame(width: 19)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(variant == nil ? [item.sourceName, folder].filter { !$0.isEmpty }.joined(separator: " · ") : item.browserName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if checked > 0 && checked < ids.count {
                            Text(t("\(checked) sur \(ids.count) sélectionnés", "\(checked) of \(ids.count) selected"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .toggleStyle(.checkbox)
            .help(item.path)
            Spacer(minLength: 10)
            if !item.isDirectory {
                Text(item.size.formatted(.byteCount(style: .file).locale(locale)))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if !item.isDirectory { previewButton(item, title: item.browserName) }
        }
        .padding(.vertical, 7)
    }

    private func previewButton(_ item: RestoreItem, title: String) -> some View {
        Button {
            model.preview(item, from: run)
        } label: {
            Image(systemName: "eye")
                .frame(minWidth: 24, minHeight: 22)
        }
        .buttonStyle(.borderless)
        .disabled(model.operation != nil)
        .help(t("Prévisualiser", "Preview"))
        .accessibilityLabel(t("Prévisualiser \(title)", "Preview \(title)"))
    }

    private func selected(_ ids: [String]) -> Binding<Bool> {
        Binding(get: { ids.allSatisfy(selection.contains) }, set: { checked in
            if checked { selection.formUnion(ids) } else { selection.subtract(ids) }
        })
    }

    private func selectionFooter(_ items: [RestoreItem]) -> some View {
        HStack(spacing: 12) {
            if items.isEmpty {
                Text(t("Sélectionnez les éléments à restaurer.", "Select the Items to Restore."))
                    .foregroundStyle(.secondary)
            } else {
                let count = items.count.formatted(.number.locale(locale))
                Text(items.count == 1 ? t("1 élément sélectionné", "1 item selected")
                     : t("\(count) éléments sélectionnés", "\(count) items selected"))
                    .monospacedDigit()
            }
            Spacer()
            Button {
                restore(items)
            } label: {
                Label(t("Restaurer la sélection…", "Restore Selection…"), systemImage: "arrow.counterclockwise")
            }
            .buttonStyle(.borderedProminent)
            .disabled(items.isEmpty || model.operation != nil)
        }
        .font(.callout)
    }

    private func emptyState<Actions: View>(icon: String, title: String, detail: String,
                                           @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 9) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
            HStack(spacing: 9) { actions() }
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 160)
    }

    private func clearFilters() {
        search = ""
        kind = .all
        sourceID = nil
        album = nil
        filterByDate = false
        includeSystemFiles = catalog.results(.init()).isEmpty
    }

    private func versionTitle(_ backup: BackupRun) -> String {
        let date = backup.started.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(locale))
        var title = "\(date) · \(backup.destinationName)"
        if backup.status == .partial { title += t(" · Partielle", " · Partial") }
        if backup.isTrash == true { title += t(" · Corbeille", " · Trash") }
        return title
    }

    private func t(_ french: String, _ english: String) -> String { model.isFrench ? french : english }
}

@MainActor
private struct RestoreThumbnail: View {
    let model: AppModel
    let run: BackupRun
    let item: RestoreItem?
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.10))
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: item.map(BrowserFileKind.symbol(for:)) ?? "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 38, height: 38)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityHidden(true)
        .task(id: ThumbnailKey(runID: run.id, itemID: item?.id)) {
            image = nil
            guard let item else { return }
            let thumbnail = await model.thumbnail(for: item, from: run, size: CGSize(width: 38, height: 38))
            if !Task.isCancelled { image = thumbnail }
        }
    }

    private struct ThumbnailKey: Equatable {
        let runID: UUID
        let itemID: String?
    }
}
