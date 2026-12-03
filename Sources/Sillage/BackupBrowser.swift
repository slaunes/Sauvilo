import AppKit
import SwiftUI

@MainActor
struct BackupBrowser: View {
    @ObservedObject var model: AppModel
    @Binding var selectedRunID: UUID?
    @Binding var selectedDay: Date?
    var openRestore: (BackupRun, BackupRestoreContext) -> Void

    @State private var loadedRunID: UUID?
    @State private var items: [RestoreItem] = []
    @State private var sources: [BrowserSource] = []
    @State private var visibleItems: [RestoreItem] = []
    @State private var completedQuery: BrowserQuery?
    @State private var selectedID: RestoreItem.ID?
    @State private var search = ""
    @State private var kind: BrowserFileKind = .all
    @State private var sourceID: String?
    @State private var sort: BrowserSort = .name
    @State private var ascending = true
    @State private var thumbnail: BrowserThumbnail?
    @State private var albumFilter: String?
    @State private var filterByDate = false
    @State private var periodStart = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()
    @State private var periodEnd = Date()

    private var locale: Locale { Locale(identifier: model.isFrench ? "fr" : "en") }

    private var runs: [BackupRun] {
        let usable = model.runs.filter { [.verified, .completed, .partial].contains($0.status) }
        guard let selectedDay else { return usable }
        return usable.filter { Calendar.current.isDate($0.started, inSameDayAs: selectedDay) }
    }

    private var selectedRun: BackupRun? {
        runs.first { $0.id == selectedRunID } ?? runs.first(where: { $0.isTrash != true }) ?? runs.first
    }

    private var query: BrowserQuery {
        BrowserQuery(runID: selectedRun?.id, loadedRunID: loadedRunID, search: search.trimmingCharacters(in: .whitespacesAndNewlines),
                     kind: kind, sourceID: sourceID, sort: sort, ascending: ascending,
                     content: BackupContentFilter(album: albumFilter, start: filterByDate ? periodStart : nil,
                                                  end: filterByDate ? periodEnd : nil))
    }

    private var selectedItem: RestoreItem? {
        guard completedQuery?.runID == selectedRun?.id else { return nil }
        return visibleItems.first { $0.id == selectedID }
    }

    private var thumbnailKey: BrowserThumbnailKey {
        BrowserThumbnailKey(runID: selectedRun?.id, itemID: selectedItem?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("Navigateur", "Browser"))
                    .font(.system(size: 28, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if selectedDay != nil {
                    Button(t("Toutes les dates", "All Dates")) {
                        selectedDay = nil
                    }
                }
            }

            if let run = selectedRun {
                selectionBar(run)
                filters
                BackupContentFilterControls(french: model.isFrench, albums: items.backupAlbumOptions,
                                            album: $albumFilter, filterByDate: $filterByDate,
                                            periodStart: $periodStart, periodEnd: $periodEnd)
                results(run)
            } else {
                emptyContent(
                    icon: "archivebox",
                    title: t("Aucune sauvegarde à parcourir", "No Backups to Browse"),
                    detail: selectedDay == nil
                        ? t("Les éléments apparaîtront ici après ta première sauvegarde.", "Items will appear here after your first backup.")
                        : t("Affiche toutes les dates pour choisir une autre sauvegarde.", "Show all dates to choose a different backup.")
                )
                .frame(minHeight: 240)
                .modifier(BrowserPanel())
            }
        }
        .accessibilityIdentifier("backupBrowser")
        .task(id: selectedRun?.id) {
            let run = selectedRun
            loadedRunID = nil
            items = []
            sources = []
            visibleItems = []
            completedQuery = nil
            selectedID = nil
            sourceID = nil
            albumFilter = nil
            guard let run else { return }
            let catalog = await model.browserItems(for: run)
            guard !Task.isCancelled, selectedRun?.id == run.id else { return }
            items = catalog
            sources = BrowserSource.options(in: catalog)
            loadedRunID = run.id
        }
        .task(id: query) {
            let requested = query
            guard requested.runID != nil, requested.runID == requested.loadedRunID else { return }
            let catalog = items
            let work = Task.detached(priority: .userInitiated) {
                requested.apply(to: catalog)
            }
            let matches = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, requested == query else { return }
            visibleItems = matches
            completedQuery = requested
            if let selectedID, !matches.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
            }
        }
        .task(id: thumbnailKey) {
            let requested = thumbnailKey
            thumbnail = nil
            guard let run = selectedRun, let item = selectedItem, !item.isDirectory else { return }
            let image = await model.thumbnail(for: item, from: run)
            guard !Task.isCancelled, requested == thumbnailKey, let image else { return }
            thumbnail = BrowserThumbnail(key: requested, image: image)
        }
    }

    private func selectionBar(_ run: BackupRun) -> some View {
        HStack(spacing: 12) {
            Picker(t("Sauvegarde", "Backup"), selection: Binding(
                get: { run.id },
                set: {
                    selectedID = nil
                    selectedRunID = $0
                }
            )) {
                ForEach(runs) { backup in
                    let name = compact(backup.destinationName)
                    let label = "\(date(backup.started)) · \(name) · \(status(backup.status))" + (backup.isTrash == true ? " · " + t("Corbeille", "Trash") : "")
                    Text(label).lineLimit(1).tag(backup.id)
                }
            }
            .accessibilityIdentifier("browserVersion")
            .help("\(date(run.started)) · \(run.destinationName)")
            .layoutPriority(1)

            Spacer(minLength: 8)
            Button {
                let context = query
                openRestore(run, BackupRestoreContext(search: context.search, kind: context.kind,
                                                      sourceID: context.sourceID, content: context.content))
            } label: {
                Label(t("Restaurer depuis cette copie", "Restore from This Backup"), systemImage: "arrow.counterclockwise")
            }
        }
        .modifier(BrowserPanel())
    }

    private var filters: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                searchField.frame(minWidth: 170)
                typePicker
                sourcePicker.frame(maxWidth: 240)
                sortMenu
            }
            VStack(alignment: .leading, spacing: 10) {
                searchField
                HStack(spacing: 12) {
                    typePicker
                    sourcePicker.frame(maxWidth: 240)
                    Spacer()
                    sortMenu
                }
            }
        }
        .padding(.horizontal, 3)
    }

    private var searchField: some View {
        TextField(t("Rechercher un nom, un chemin ou un type MIME", "Search by Name, Path or MIME Type"), text: $search)
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("browserSearch")
    }

    private var typePicker: some View {
        Picker(t("Type", "Type"), selection: $kind) {
            ForEach(BrowserFileKind.allCases) { kind in
                Text(kind.title(french: model.isFrench)).tag(kind)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("browserFileKind")
    }

    private var sourcePicker: some View {
        Picker(t("Source", "Source"), selection: $sourceID) {
            Text(t("Toutes", "All")).tag(String?.none)
            ForEach(sources) { source in
                Text(compact(source.name)).tag(Optional(source.id))
            }
        }
        .accessibilityIdentifier("browserSource")
    }

    private var sortMenu: some View {
        Menu {
            Picker(t("Trier par", "Sort By"), selection: $sort) {
                ForEach(BrowserSort.allCases) { field in
                    Text(field.title(french: model.isFrench)).tag(field)
                }
            }
            Divider()
            Picker(t("Ordre", "Order"), selection: $ascending) {
                Text(t("Croissant", "Ascending")).tag(true)
                Text(t("Décroissant", "Descending")).tag(false)
            }
        } label: {
            Label(t("Trier", "Sort"), systemImage: "line.3.horizontal.decrease.circle")
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("browserSort")
    }

    @ViewBuilder
    private func results(_ run: BackupRun) -> some View {
        if loadedRunID != run.id || completedQuery?.runID != run.id {
            ProgressView(t("Chargement des éléments…", "Loading Items…"))
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: 240)
                .modifier(BrowserPanel())
        } else if items.isEmpty {
            emptyContent(
                icon: "folder",
                title: t("Aucun élément dans cette copie", "No Items in This Backup"),
                detail: t("Le navigateur affiche les fichiers enregistrés dans la version sélectionnée.", "The browser shows the files saved in the selected version.")
            )
            .frame(minHeight: 240)
            .modifier(BrowserPanel())
        } else if visibleItems.isEmpty {
            emptyContent(
                icon: "magnifyingglass",
                title: t("Aucun résultat", "No Results"),
                detail: t("Essaie un autre mot-clé ou modifie les filtres.", "Try a different keyword or change the filters.")
            )
            .frame(minHeight: 240)
            .modifier(BrowserPanel())
        } else {
            VStack(alignment: .leading, spacing: 8) {
                let shown = visibleItems.count.formatted(.number.locale(locale))
                let all = items.count.formatted(.number.locale(locale))
                HStack(spacing: 8) {
                    Text(t("\(shown) sur \(all) éléments", "\(shown) of \(all) items"))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if completedQuery != query {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.leading, 4)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        fileTable.frame(minWidth: 470)
                        inspector(run).frame(width: 245)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        fileTable
                        inspector(run)
                    }
                }
            }
        }
    }

    private var fileTable: some View {
        Table(visibleItems, selection: $selectedID) {
            TableColumn(t("Nom", "Name")) { item in
                HStack(spacing: 7) {
                    Image(systemName: BrowserFileKind.symbol(for: item))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 15)
                        .accessibilityHidden(true)
                    Text(item.browserName)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(item.path)
            }.width(min: 125, ideal: 230)
            TableColumn(t("Taille", "Size")) { item in
                Text(item.isDirectory ? "—" : bytes(item.size))
                    .monospacedDigit()
                    .lineLimit(1)
            }.width(min: 52, ideal: 76)
            TableColumn(t("Création", "Created")) { item in
                Text(item.created.map { date($0, includeTime: false) } ?? "—")
                    .lineLimit(1)
            }.width(min: 87, ideal: 108)
            TableColumn(t("Type MIME", "MIME Type")) { item in
                Text(item.mimeType ?? "—")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(item.mimeType ?? "")
            }.width(min: 90, ideal: 135)
        }
        .frame(height: 370)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(.quaternary, lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("browserTable")
    }

    @ViewBuilder
    private func inspector(_ run: BackupRun) -> some View {
        Group {
            if let item = selectedItem {
                VStack(alignment: .leading, spacing: 10) {
                    Text(t("Informations", "Information"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    if let thumbnail, thumbnail.key == thumbnailKey {
                        Image(nsImage: thumbnail.image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .frame(height: 114)
                            .accessibilityLabel(t("Aperçu de \(item.browserName)", "Preview of \(item.browserName)"))
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.browserName)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(item.browserName)
                        Text(item.path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(item.path)
                    }
                    Divider()
                    information(t("Source", "Source"), value: item.sourceName)
                    if let category = item.exportCategory {
                        information(t("Origine de l’export", "Export Origin"), value: ICloudCoverageCategory(rawValue: category)?.title(french: model.isFrench) ?? category)
                    }
                    if let exported = item.exportedAt {
                        information(t("Date de l’export", "Export Date"), value: date(exported))
                    }
                    information(t("Taille", "Size"), value: item.isDirectory
                        ? t("Dossier", "Folder")
                        : "\(bytes(item.size)) · \(item.size.formatted(.number.locale(locale))) \(t("octets", "bytes"))")
                    information(t("Création", "Created"), value: item.created.map { date($0) } ?? unavailable)
                    information(t("Modification", "Modified"), value: date(item.modified))
                    information(t("Type MIME", "MIME Type"), value: item.mimeType ?? unavailable)
                    if !item.backupAlbums.isEmpty {
                        information(t("Albums", "Albums"), value: item.backupAlbums.joined(separator: " · "))
                    }
                    if let favorite = item.favorite {
                        information(t("Favori", "Favorite"), value: favorite ? t("Oui", "Yes") : t("Non", "No"))
                    }
                    if let checksum = item.checksum, !checksum.isEmpty {
                        information("SHA-256", value: checksum)
                    }
                    HStack(spacing: 7) {
                        if !item.isDirectory {
                            Button {
                                model.preview(item, from: run)
                            } label: {
                                Label(t("Aperçu", "Preview"), systemImage: "eye")
                            }
                            .accessibilityIdentifier("browserPreview")
                        }
                        Button {
                            restore(item, from: run)
                        } label: {
                            Label(t("Restaurer…", "Restore…"), systemImage: "arrow.counterclockwise")
                        }
                        .accessibilityIdentifier("browserRestore")
                    }
                    .disabled(model.operation != nil)
                }
            } else {
                emptyContent(
                    icon: "info.circle",
                    title: t("Informations", "Information"),
                    detail: t("Sélectionne un élément pour consulter ses informations.", "Select an item to see its information.")
                )
                .frame(minHeight: 125)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .modifier(BrowserPanel())
    }

    private var unavailable: String { t("Non disponible", "Unavailable") }

    private func information(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(value)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func emptyContent(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 7) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func t(_ french: String, _ english: String) -> String { model.t(french, english) }

    private func compact(_ value: String) -> String {
        let prefix = value.prefix(30)
        return prefix.endIndex == value.endIndex ? value : String(prefix) + "…"
    }

    private func date(_ value: Date, includeTime: Bool = true) -> String {
        if includeTime {
            value.formatted(.dateTime.day().month(.abbreviated).year().hour().minute().locale(locale))
        } else {
            value.formatted(.dateTime.day().month(.abbreviated).year().locale(locale))
        }
    }

    private func bytes(_ size: Int64) -> String {
        size.formatted(.byteCount(style: .file).locale(locale))
    }

    private func status(_ value: RunStatus) -> String {
        switch value {
        case .verified: t("Vérifiée", "Verified")
        case .completed: t("Terminée", "Completed")
        case .partial: t("Partielle", "Partial")
        case .failed: t("Échec", "Failed")
        case .stopped: t("Arrêtée", "Stopped")
        }
    }

    private func restore(_ item: RestoreItem, from run: BackupRun) {
        let panel = NSOpenPanel()
        panel.title = t("Destination de restauration", "Restore Destination")
        panel.prompt = t("Restaurer ici", "Restore Here")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.restore([item], from: run, to: folder)
    }
}

private struct BrowserPanel: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(.quaternary, lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct BrowserThumbnailKey: Equatable {
    let runID: UUID?
    let itemID: RestoreItem.ID?
}

private struct BrowserThumbnail {
    let key: BrowserThumbnailKey
    let image: NSImage
}

private enum BrowserSort: String, CaseIterable, Identifiable, Sendable {
    case name, size, created, mime

    var id: Self { self }

    func title(french: Bool) -> String {
        switch self {
        case .name: french ? "Nom" : "Name"
        case .size: french ? "Taille" : "Size"
        case .created: french ? "Date de création" : "Creation Date"
        case .mime: french ? "Type MIME" : "MIME Type"
        }
    }
}

private struct BrowserQuery: Equatable, Sendable {
    var runID: UUID?
    var loadedRunID: UUID?
    var search: String
    var kind: BrowserFileKind
    var sourceID: String?
    var sort: BrowserSort
    var ascending: Bool
    var content: BackupContentFilter

    func apply(to items: [RestoreItem]) -> [RestoreItem] {
        let found = items.filter { item in
            guard !Task.isCancelled else { return false }
            if let sourceID, item.browserSourceID != sourceID { return false }
            if kind != .all, BrowserFileKind.category(for: item) != kind { return false }
            if !content.includes(item) { return false }
            return search.isEmpty || item.path.localizedStandardContains(search)
                || item.sourceName.localizedStandardContains(search)
                || item.mimeType?.localizedStandardContains(search) == true
        }
        guard !Task.isCancelled else { return [] }
        return found.sorted { first, second in
            let order: ComparisonResult
            switch sort {
            case .name:
                order = first.browserName.localizedStandardCompare(second.browserName)
            case .size:
                order = Self.compare(first.size, second.size)
            case .created:
                if (first.created == nil) != (second.created == nil) { return second.created == nil }
                order = Self.compare(first.created ?? .distantPast, second.created ?? .distantPast)
            case .mime:
                if (first.mimeType == nil) != (second.mimeType == nil) { return second.mimeType == nil }
                order = (first.mimeType ?? "").localizedStandardCompare(second.mimeType ?? "")
            }
            if order == .orderedSame {
                return first.id.localizedStandardCompare(second.id) == .orderedAscending
            }
            return ascending ? order == .orderedAscending : order == .orderedDescending
        }
    }

    private static func compare<T: Comparable>(_ first: T, _ second: T) -> ComparisonResult {
        if first == second { return .orderedSame }
        return first < second ? .orderedAscending : .orderedDescending
    }
}

@MainActor
struct BackupContentFilterControls: View {
    let french: Bool
    let albums: [String]
    @Binding var album: String?
    @Binding var filterByDate: Bool
    @Binding var periodStart: Date
    @Binding var periodEnd: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { albumPicker; periodToggle; if filterByDate { periodDates } }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 12) { albumPicker; periodToggle }
                    if filterByDate { periodDates }
                }
            }
            if filterByDate {
                Text(french ? "La période utilise la date de création originale. Les éléments sans date sont exclus." : "The period uses the original creation date. Items without a creation date are excluded.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 3)
        .accessibilityIdentifier("backupContentFilters")
    }

    private var albumPicker: some View {
        Picker(french ? "Album" : "Album", selection: $album) {
            Text(french ? "Tous les albums et fichiers" : "All Albums and Files").tag(String?.none)
            ForEach(albums, id: \.self) { name in
                Text(name).lineLimit(1).truncationMode(.middle).tag(Optional(name))
            }
        }
        .frame(maxWidth: 270)
        .help(album ?? (french ? "Tous les albums et fichiers" : "All Albums and Files"))
        .disabled(albums.isEmpty)
        .accessibilityIdentifier("backupAlbumFilter")
    }

    private var periodToggle: some View {
        Toggle(french ? "Période de création" : "Creation Period", isOn: $filterByDate)
            .toggleStyle(.checkbox)
            .fixedSize()
            .accessibilityIdentifier("backupPeriodFilter")
    }

    private var periodDates: some View {
        HStack(spacing: 8) {
            DatePicker(french ? "Du" : "From", selection: $periodStart, in: ...periodEnd, displayedComponents: .date)
                .accessibilityIdentifier("backupPeriodStart")
            DatePicker(french ? "au" : "to", selection: $periodEnd, in: periodStart..., displayedComponents: .date)
                .accessibilityIdentifier("backupPeriodEnd")
        }
        .fixedSize()
    }
}
