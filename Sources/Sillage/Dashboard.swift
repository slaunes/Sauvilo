import AppKit
import SwiftUI
import UniformTypeIdentifiers

private enum SillagePage: String, CaseIterable, Identifiable {
    case overview, browser, restore, accounts, sources, destinations, history, settings
    var id: Self { self }

    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .browser: "folder"
        case .restore: "arrow.counterclockwise.circle"
        case .accounts: "person.crop.circle"
        case .sources: "externaldrive.badge.icloud"
        case .destinations: "externaldrive"
        case .history: "clock"
        case .settings: "gearshape"
        }
    }

    func title(_ french: Bool) -> String {
        switch self {
        case .overview: french ? "Vue d’ensemble" : "Overview"
        case .browser: french ? "Navigateur" : "Browser"
        case .restore: french ? "Restaurer" : "Restore"
        case .accounts: french ? "Comptes et accès" : "Accounts & Access"
        case .sources: french ? "Sources" : "Sources"
        case .destinations: french ? "Destinations" : "Destinations"
        case .history: french ? "Historique" : "History"
        case .settings: french ? "Réglages" : "Settings"
        }
    }
}

private struct SillageRail: View {
    @Binding var page: SillagePage
    let french: Bool
    @State private var showsLabels = true

    var body: some View {
        VStack(spacing: 5) {
            Button {
                showsLabels.toggle()
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 16))
                    .frame(width: 42, height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(sidebarAction)
            .accessibilityLabel(sidebarAction)
            .frame(width: showsLabels ? 148 : 42, alignment: .leading)
            ForEach(SillagePage.allCases.filter { $0 != .settings }) { item in
                navigationButton(item)
            }
            Spacer(minLength: 14)
            navigationButton(.settings)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 11)
        .modifier(SillageRailSurface())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(french ? "Navigation" : "Navigation")
    }

    private var sidebarAction: String {
        if showsLabels { return french ? "Réduire la barre latérale" : "Collapse Sidebar" }
        return french ? "Développer la barre latérale" : "Expand Sidebar"
    }

    private func navigationButton(_ item: SillagePage) -> some View {
        Button {
            page = item
        } label: {
            HStack(spacing: 0) {
                Image(systemName: item.symbol)
                    .font(.system(size: 16, weight: page == item ? .semibold : .medium))
                    .foregroundStyle(page == item ? Color.accentColor : Color.secondary)
                    .frame(width: 42)
                if showsLabels {
                    Text(item.title(french))
                        .font(.callout.weight(page == item ? .semibold : .regular))
                        .lineLimit(1)
                }
            }
            .frame(width: showsLabels ? 148 : 42, height: 36, alignment: .leading)
            .background(page == item ? AnyShapeStyle(Color.accentColor.opacity(0.15)) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(item.title(french))
        .accessibilityLabel(item.title(french))
        .accessibilityAddTraits(page == item ? .isSelected : [])
    }
}

private struct SillageRailSurface: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(in: RoundedRectangle(cornerRadius: 21, style: .continuous))
        } else {
            fallback(content)
        }
        #else
        fallback(content)
        #endif
    }

    private func fallback(_ content: Content) -> some View {
        content
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .strokeBorder(.quaternary, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.035), radius: 10, y: 4)
    }
}

private struct SillagePanel<Content: View>: View {
    var accented = false
    var minimumHeight: CGFloat?
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: minimumHeight, maxHeight: .infinity, alignment: .topLeading)
            .background {
                let panel = RoundedRectangle(cornerRadius: 18, style: .continuous)
                panel.fill(.regularMaterial)
                if accented {
                    panel.fill(
                        LinearGradient(
                            colors: [.accentColor.opacity(0.20), .accentColor.opacity(0.045)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(accented ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.quaternary),
                                  lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.025), radius: 11, y: 4)
    }
}

private struct OverviewPanelRow: Layout {
    var minimumWidths: [CGFloat]
    var trailingWidth: ClosedRange<CGFloat>?
    private let spacing: CGFloat = 15

    private var minimumRowWidth: CGFloat {
        minimumWidths.reduce(0, +) + spacing * CGFloat(max(0, minimumWidths.count - 1))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.width ?? minimumRowWidth
        let width = proposedWidth.isFinite ? max(0, proposedWidth) : minimumRowWidth
        let arrangement = measure(width: width, subviews: subviews)
        let height = arrangement.horizontal
            ? arrangement.sizes.map(\.height).max() ?? 0
            : arrangement.sizes.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, subviews.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let arrangement = measure(width: bounds.width, subviews: subviews)
        let rowHeight = arrangement.sizes.map(\.height).max() ?? 0
        var origin = bounds.origin
        for (view, size) in zip(subviews, arrangement.sizes) {
            view.place(at: origin, anchor: .topLeading, proposal: ProposedViewSize(
                width: size.width, height: arrangement.horizontal ? rowHeight : size.height))
            if arrangement.horizontal { origin.x += size.width + spacing }
            else { origin.y += size.height + spacing }
        }
    }

    private func measure(width: CGFloat, subviews: Subviews) -> (horizontal: Bool, sizes: [CGSize]) {
        let horizontal = subviews.count == minimumWidths.count && width >= minimumRowWidth
        var widths = Array(repeating: width, count: subviews.count)
        if horizontal {
            if let trailingWidth, subviews.count == 2 {
                let trailing = min(trailingWidth.upperBound, width - minimumWidths[0] - spacing,
                                   max(trailingWidth.lowerBound, width * 0.34))
                widths = [width - trailing - spacing, trailing]
            } else {
                let extra = (width - minimumRowWidth) / CGFloat(max(1, subviews.count))
                widths = minimumWidths.map { $0 + extra }
            }
        }
        return (horizontal, zip(subviews, widths).map { view, panelWidth in
            CGSize(width: panelWidth, height: view.sizeThatFits(ProposedViewSize(width: panelWidth, height: nil)).height)
        })
    }
}

private struct SillageHeading: View {
    let title: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 7) {
            if let symbol {
                Image(systemName: symbol)
                    .foregroundStyle(Color.accentColor)
                    .font(.callout.weight(.medium))
                    .accessibilityHidden(true)
            }
            Text(title).font(.headline.weight(.semibold))
        }
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SillageField: View {
    let title: String
    var symbol: String? = nil
    let detail: String
    var tone: Color = .secondary
    var keepsDetailVisible = false

    var body: some View {
        HStack(spacing: 7) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.callout)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 16)
                    .accessibilityHidden(true)
            }
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(Text(verbatim: title))
                .layoutPriority(1)
            Spacer(minLength: 6)
            Text(detail)
                .foregroundStyle(tone)
                .font(.callout.monospacedDigit())
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: keepsDetailVisible, vertical: false)
                .help(Text(verbatim: detail))
        }
        .frame(minHeight: 27)
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

private struct SillagePageTitle<Actions: View>: View {
    let title: String
    let detail: String?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(alignment: .center, spacing: 15) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 28, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let detail {
                    Text(detail).foregroundStyle(.secondary)
                }
            }
            Spacer()
            actions()
        }
    }
}

private struct SillageStatus: View {
    let title: String
    let symbol: String
    let tone: Color

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tone)
        }
        .font(.callout.weight(.medium))
        .labelStyle(.titleAndIcon)
    }
}

private struct SillageTimelinePoint: Identifiable {
    let date: Date
    let label: String
    let fullLabel: String
    let count: Int
    var id: Date { date }
}

private struct SillageTimeline: View {
    let points: [SillageTimelinePoint]
    let selected: Date?
    let select: (SillageTimelinePoint) -> Void

    private var maximum: Double { Double(max(points.map(\.count).max() ?? 0, 1)) }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(points) { point in
                Button {
                    select(point)
                } label: {
                    let highlighted = point.id == selected
                    VStack(spacing: 7) {
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.accentColor.opacity(point.count == 0 ? 0.06 : 0.12))
                            if point.count > 0 {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.accentColor.opacity(highlighted ? 0.95 : 0.4))
                                    .frame(height: max(14, 56 * Double(point.count) / maximum))
                            }
                        }
                        .frame(height: 56)
                        Text(point.label)
                            .font(.caption.monospacedDigit().weight(highlighted ? .semibold : .regular))
                            .foregroundStyle(highlighted ? Color.accentColor : Color.secondary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .disabled(point.count == 0)
                .accessibilityLabel(point.fullLabel)
                .accessibilityAddTraits(point.id == selected ? .isSelected : [])
                .help(point.fullLabel)
            }
        }
    }
}

@MainActor
private func selectFileDirectory(title: String, prompt: String, canCreate: Bool = false,
                                 acceptsFiles: Bool = false) -> URL? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.prompt = prompt
    panel.canChooseDirectories = true
    panel.canChooseFiles = acceptsFiles
    panel.canCreateDirectories = canCreate
    panel.allowsMultipleSelection = false
    guard panel.runModal() == .OK else { return nil }
    return panel.url
}

@MainActor
struct Dashboard: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page: SillagePage = ProcessInfo.processInfo.arguments.contains("--show-accounts") ? .accounts : .overview
    @State private var editor: SillageEditor?
    @State private var browserDay: Date?
    @State private var browserRunID: UUID?
    @State private var selectedDay: Date?
    @State private var selectedRunID: UUID?
    @State private var runDetails: SillageRunDetails?
    @State private var restoreContext: BackupRestoreContext?
    @State private var restorePresentationID = UUID()
    @State private var backupReview: SillageBackupReview?
    @State private var preparingBackup = false
    @State private var preflightTask: Task<Void, Never>?
    @State private var localMessage: String?
    @State private var deleteSource: BackupSource?
    @State private var deleteDestination: BackupDestination?

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            SillageRail(page: $page, french: model.isFrench)
                .padding(.vertical, 18)
            VStack(spacing: 0) {
                if page != .overview, let operation = model.operation {
                    SillagePanel(accented: true) {
                        VStack(alignment: .leading, spacing: 8) {
                            SillageHeading(title: operation.title, symbol: "arrow.clockwise")
                            progress(for: operation)
                            operationDetail(operation)
                            operationButtons(for: operation)
                        }
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 1320)
                    .padding(.top, 20)
                    .padding(.trailing, 3)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 17) { content }
                        .frame(maxWidth: 1320, alignment: .leading)
                        .padding(.vertical, 20)
                        .padding(.trailing, 3)
                        .frame(maxWidth: .infinity, alignment: .top)
                }
                .scrollClipDisabled()
            }
        }
        .padding(.horizontal, 17)
        .background {
            Color(nsColor: .windowBackgroundColor)
                .ignoresSafeArea()
        }
        .transaction { transaction in
            if reduceMotion { transaction.animation = nil }
        }
        .onChange(of: model.backupRequested, initial: true) { _, requested in
            guard requested else { return }
            let destinationID = model.requestedDestinationID
            model.consumeBackupRequest()
            begin(destinationID: destinationID)
        }
        .onChange(of: model.browserRequested, initial: true) { _, requested in
            guard requested else { return }
            if page != .browser { showBrowser() }
            model.consumeBrowserRequest()
        }
        .sheet(item: $editor) { edit in
            switch edit {
            case .source(let existing):
                SillageSourceEditor(model: model, existing: existing)
            case .addAccountSource(let kind):
                SillageSourceEditor(model: model, existing: nil, initialKind: kind)
            case .protectedExport:
                SillageSourceEditor(model: model, existing: nil, initialKind: .exportArchive, requiresEncryption: true)
            case .iCloud:
                SauviloICloudSetup(model: model) { needsDestination in
                    page = needsDestination ? .destinations : .overview
                }
            case .iCloudCoverage:
                SauviloICloudCoverage(model: model, onConfigure: {
                    editor = .iCloud
                }, onConfigureSource: { kind in
                    configureAccountSource(kind)
                }, onGuide: { category in
                    editor = .guidedExport(category, nil)
                })
            case .guidedExport(let category, let existing):
                SauviloGuidedExport(model: model, category: category, existingSource: existing) { source in
                    if let index = model.sources.firstIndex(where: { $0.id == source.id }) {
                        model.sources[index] = source
                    } else {
                        model.sources.append(source)
                    }
                    editor = nil
                    page = .sources
                }
            case .destination(let existing):
                SillageDestinationEditor(model: model, existing: existing)
            case .schedule:
                SillageScheduleEditor(model: model)
            }
        }
        .sheet(item: $runDetails) { detail in
            details(for: detail.run)
        }
        .sheet(item: $backupReview) { review in
            backupConfirmation(review)
        }
        .sheet(item: Binding(get: { model.restoreReport }, set: { value in
            if value == nil { model.dismissRestoreReport() }
        })) { report in
            SillageRestoreReportSheet(model: model, report: report)
        }
        .alert(t("Sauvilo", "Sauvilo"), isPresented: messagePresented) {
            Button(t("OK", "OK")) {
                localMessage = nil
                model.dismissMessage()
            }
        } message: {
            Text(localMessage ?? model.message ?? "")
        }
        .confirmationDialog(t("Retirer cette source ?", "Remove this source?"), isPresented: sourceRemovalPresented) {
            Button(t("Retirer", "Remove"), role: .destructive) {
                if let id = deleteSource?.id {
                    model.sources.removeAll { $0.id == id }
                }
                deleteSource = nil
            }
            Button(t("Annuler", "Cancel"), role: .cancel) { deleteSource = nil }
        } message: {
            Text(t("Les copies déjà enregistrées restent accessibles.", "Existing copies remain accessible."))
        }
        .confirmationDialog(t("Retirer cette destination ?", "Remove this destination?"),
                            isPresented: destinationRemovalPresented) {
            Button(t("Retirer", "Remove"), role: .destructive) {
                if let id = deleteDestination?.id {
                    model.destinations.removeAll { $0.id == id }
                }
                deleteDestination = nil
            }
            Button(t("Annuler", "Cancel"), role: .cancel) { deleteDestination = nil }
        } message: {
            Text(t("Pour restaurer une copie de cette destination, ajoutez-la de nouveau puis importez ses sauvegardes.",
                   "To restore a copy from this destination, add it again and import its backups."))
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page {
        case .overview: overview
        case .browser:
            BackupBrowser(model: model, selectedRunID: $browserRunID, selectedDay: $browserDay) { run, context in
                showRestore(day: browserDay, run: run, context: context)
            }
        case .restore: restorePage
        case .accounts: accountsPage
        case .sources: sourcePage
        case .destinations: destinationPage
        case .history: historyPage
        case .settings: settingsPage
        }
    }

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }

    private var messagePresented: Binding<Bool> {
        Binding(get: { localMessage != nil || model.message != nil }, set: { value in
            if !value {
                localMessage = nil
                model.dismissMessage()
            }
        })
    }

    private var sourceRemovalPresented: Binding<Bool> {
        Binding(get: { deleteSource != nil }, set: { if !$0 { deleteSource = nil } })
    }

    private var destinationRemovalPresented: Binding<Bool> {
        Binding(get: { deleteDestination != nil }, set: { if !$0 { deleteDestination = nil } })
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 16) {
            SillagePageTitle(title: page.title(model.isFrench), detail: nil) {
                Button {
                    page = .accounts
                } label: {
                    Label(t("Comptes et accès", "Accounts & Access"), systemImage: "person.crop.circle")
                }
                .buttonStyle(.bordered)
            }
            OverviewPanelRow(minimumWidths: [400, 285], trailingWidth: 285...440) {
                backupPanel
                timelinePanel
            }
            OverviewPanelRow(minimumWidths: [205, 195, 230]) {
                overviewSources
                overviewDestinations
                overviewPlan
            }
            SillagePanel {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SillageHeading(title: t("Activité récente", "Recent activity"), symbol: "clock")
                        Spacer()
                        Button {
                            page = .history
                        } label: {
                            Label(t("Voir l’historique", "View history"), systemImage: "chevron.right")
                                .labelStyle(.titleOnly)
                        }
                        .buttonStyle(.link)
                    }
                    activityRows(Array(model.runs.prefix(4)))
                }
            }
        }
    }

    private var backupPanel: some View {
        SillagePanel(accented: true, minimumHeight: 182) {
            VStack(alignment: .leading, spacing: 11) {
                if let operation = model.operation {
                    SillageStatus(title: operation.paused ? t("En pause", "Paused") : t("En cours", "In progress"),
                                  symbol: operation.paused ? "pause.circle.fill" : "arrow.clockwise",
                                  tone: .accentColor)
                    Text(operation.title)
                        .font(.system(size: 24, weight: .semibold))
                        .lineLimit(1)
                    progress(for: operation)
                    operationDetail(operation)
                    operationButtons(for: operation)
                } else {
                    if preparingBackup {
                        SillageStatus(title: t("Analyse des sources", "Scanning Sources"), symbol: "magnifyingglass", tone: .accentColor)
                        Text(t("Préparation de l’aperçu", "Preparing the Preview"))
                            .font(.system(size: 24, weight: .semibold))
                        HStack {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel(t("Analyse des éléments à sauvegarder", "Scanning Items to Back Up"))
                            Button(t("Annuler l’analyse", "Cancel Scan")) { preflightTask?.cancel() }
                                .buttonStyle(.link)
                                .accessibilityIdentifier("cancelBackupPreview")
                        }
                        Text(t("Comparaison des sources avec la dernière copie de chaque destination…",
                               "Comparing Sources with the Latest Backup on Each Destination…"))
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        backupState
                    }
                    Spacer(minLength: 2)
                    HStack(spacing: 9) {
                        Button {
                            begin()
                        } label: {
                            Label(t("Sauvegarder maintenant", "Back Up Now"), systemImage: "arrow.down.to.line")
                        }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("b", modifiers: [.command])
                        .disabled(preparingBackup || !canBackUp)
                        Button {
                            showRestore()
                        } label: {
                            Label(t("Restaurer des fichiers…", "Restore Files…"), systemImage: "arrow.counterclockwise")
                        }
                        .buttonStyle(.bordered)
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                    }
                    .controlSize(.large)
                }
            }
        }
    }

    @ViewBuilder
    private var backupState: some View {
        if let run = model.runs.first(where: { $0.isTrash != true }) {
            Text([.failed, .stopped].contains(run.status)
                 ? t("Dernière tentative", "Latest Attempt") : t("Dernière sauvegarde", "Latest Backup"))
                .font(.system(size: 25, weight: .semibold))
            TimelineView(.everyMinute) { context in
                HStack(spacing: 8) {
                    status(for: run.status)
                    Text("·").accessibilityHidden(true)
                    Text(relativeAge(of: run.started, at: context.date))
                }
                .font(.callout)
                .accessibilityElement(children: .combine)
            }
            compactText("\(format(run.started)) · \(run.destinationName)")
                .foregroundStyle(.secondary)
            if [.partial, .failed, .stopped].contains(run.status) {
                reportButton(for: run)
            } else if canRevealBackup(run) {
                revealBackupButton(run).buttonStyle(.link)
            }
        } else {
            SillageStatus(title: t("Première sauvegarde", "First backup"),
                          symbol: "clock.badge.plus", tone: .accentColor)
            Text(t("Préparer une sauvegarde", "Set Up a Backup"))
                .font(.system(size: 25, weight: .semibold))
            if !canBackUp {
                HStack(spacing: 8) {
                    Text(t("Choisissez une source et une destination.", "Choose a source and a destination."))
                        .foregroundStyle(.secondary)
                    if !model.sources.contains(where: \.enabled) {
                        Button(t("Ajouter une source…", "Add a Source…")) {
                            page = .sources
                        }.buttonStyle(.link)
                    } else if !model.destinations.contains(where: \.enabled) {
                        Button(t("Choisir une destination…", "Choose Destination…")) {
                            if model.destinations.isEmpty { editor = .destination(nil) } else { page = .destinations }
                        }.buttonStyle(.link)
                    }
                }
            } else {
                Text(t("Les sources et destinations sont prêtes.", "Your sources and destinations are ready."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var canBackUp: Bool {
        model.sources.contains(where: \.enabled) && model.destinations.contains(where: \.enabled)
    }

    private func progress(for operation: OperationState) -> some View {
        let total = max(operation.total, 0)
        let completed = min(max(operation.completed, 0), total)
        let label = progressLabel(for: operation)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                compactText(label)
                    .font(.caption.weight(.medium))
                if let fraction = operation.fraction {
                    let percent = fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
                    Text(percent).font(.subheadline.weight(.semibold).monospacedDigit())
                }
            }
            VStack(spacing: 5) {
                if total > 0 {
                    ProgressView(value: Double(completed), total: Double(total))
                } else if operation.paused {
                    ProgressView(value: 0.0)
                } else {
                    ProgressView()
                }
            }
            .progressViewStyle(.linear)
            .controlSize(.large)
            .accessibilityLabel(label)
            if total > 0 {
                let count = completed.formatted(.number.locale(locale))
                let totalCount = total.formatted(.number.locale(locale))
                HStack {
                    Text(t("\(count) éléments sur \(totalCount)", "\(count) of \(totalCount) items"))
                    Spacer(minLength: 8)
                    if completed < total {
                        let remaining = (total - completed).formatted(.number.locale(locale))
                        let remainingLabel = total - completed == 1
                            ? t("\(remaining) restant", "\(remaining) remaining")
                            : t("\(remaining) restants", "\(remaining) remaining")
                        Text(remainingLabel)
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private func progressLabel(for operation: OperationState) -> String {
        if operation.paused { return t("En pause", "Paused") }
        let phase = operation.phase?.title(french: model.isFrench) ?? t("Progression", "Progress")
        return [phase, operation.phaseContext].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func operationDetail(_ operation: OperationState) -> some View {
        if let destination = operation.destinationName {
            let item = operation.destinationIndex.formatted(.number.locale(locale))
            let count = operation.destinationCount.formatted(.number.locale(locale))
            let title = operation.destinationCount > 1
                ? t("Destination \(item) sur \(count)", "Destination \(item) of \(count)")
                : t("Destination", "Destination")
            compactText("\(title) · \(destination)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        compactText(operation.detail)
            .font(.callout)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            .accessibilityHidden(operation.detail.isEmpty)
    }

    private func compactText(_ value: String) -> some View {
        Text(verbatim: value.isEmpty ? " " : value)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            .help(Text(verbatim: value))
    }

    private func operationButtons(for operation: OperationState) -> some View {
        HStack(spacing: 9) {
            if operation.canPause {
                Button {
                    operation.paused ? model.resume() : model.pause()
                } label: {
                    Label(operation.paused ? t("Reprendre", "Resume") : t("Mettre en pause", "Pause"),
                          systemImage: operation.paused ? "play.fill" : "pause.fill")
                }.buttonStyle(.borderedProminent)
            }
            Button {
                model.stop()
            } label: {
                Label(t("Arrêter", "Stop"), systemImage: "stop.fill")
            }.buttonStyle(.bordered)
            Spacer()
        }
        .controlSize(.regular)
    }

    private var timelinePanel: some View {
        SillagePanel(minimumHeight: 182) {
            TimelineView(.everyMinute) { context in
                let destinationIDs = Set(model.destinations.map(\.id))
                let recoveryHistory = restorableRuns.filter { destinationIDs.contains($0.destinationID) }
                let points = recoveryWeek(ending: context.date, runs: recoveryHistory)
                VStack(alignment: .leading, spacing: 9) {
                    SillageHeading(title: t("Points de restauration", "Restore Points"), symbol: "clock.arrow.circlepath")
                    if let newest = points.last(where: { $0.count > 0 }) {
                        Text(t("7 derniers jours", "Last 7 days")).foregroundStyle(.secondary)
                        if let last = recoveryHistory.first, last.id != model.runs.first(where: { $0.isTrash != true })?.id {
                            let age = relativeAge(of: last.started, at: context.date)
                            Text(last.isTrash == true ? t("Dernier point dans la corbeille · \(age)", "Latest Point in Trash · \(age)")
                                 : t("Dernière copie connue · \(age)", "Latest Known Backup · \(age)"))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        SillageTimeline(points: points, selected: browserDay ?? newest.date) { point in
                            showBrowser(day: point.date)
                        }
                        Button(t("Parcourir les versions", "Browse Versions")) { showBrowser() }
                            .buttonStyle(.link)
                    } else if let last = recoveryHistory.first {
                        Text(t("Aucune copie depuis 7 jours", "No Backups in the Last 7 Days"))
                            .font(.body.weight(.medium))
                        Text(last.isTrash == true
                             ? t("Dernier point dans la corbeille · \(format(last.started))",
                                 "Latest Point in Trash · \(format(last.started))")
                             : t("Dernière copie connue · \(format(last.started))",
                                 "Latest Known Backup · \(format(last.started))"))
                            .font(.callout).foregroundStyle(.secondary)
                        Button(t("Voir la dernière copie", "View Latest Backup")) { showBrowser(run: last) }
                            .buttonStyle(.link)
                    } else if !restorableRuns.isEmpty {
                        Text(t("Les destinations des copies précédentes ne sont plus configurées.",
                               "Destinations for Earlier Backups Are No Longer Configured."))
                            .font(.callout)
                        Button(t("Ouvrir les destinations…", "Open Destinations…")) { page = .destinations }
                            .buttonStyle(.link)
                    } else {
                        Text(t("Aucune copie disponible", "No Backups Available"))
                            .font(.body.weight(.medium))
                        Text(t("Les points de restauration apparaîtront après la première sauvegarde.",
                               "Restore points appear after the first backup."))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func recoveryWeek(ending date: Date, runs: [BackupRun]) -> [SillageTimelinePoint] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: date)
        return (0..<7).reversed().compactMap { offset in
            guard let day = cal.date(byAdding: .day, value: -offset, to: today) else { return nil }
            let count = runs.filter { cal.isDate($0.started, inSameDayAs: day) }.count
            let dayLabel = day.formatted(.dateTime.day().month(.wide).locale(locale))
            let countLabel = count == 1 ? t("1 copie disponible", "1 backup available")
                : t("\(count) copies disponibles", "\(count) backups available")
            return SillageTimelinePoint(date: day, label: String(cal.component(.day, from: day)),
                                        fullLabel: "\(dayLabel) · \(countLabel)", count: count)
        }
    }

    private var overviewSources: some View {
        SillagePanel(minimumHeight: 165) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SillageHeading(title: t("Sources", "Sources"))
                    Spacer(minLength: 0)
                    overviewLink(.sources)
                }
                if model.sources.isEmpty {
                    Text(t("Aucune source configurée.", "No sources configured."))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
                let enabled = model.sources.filter(\.enabled)
                let visible = enabled.isEmpty ? model.sources : enabled
                if let run = activeRestorableRuns.first, !visible.isEmpty {
                    Text(t("Dernière copie · \(formatShort(run.started))", "Latest Backup · \(formatShort(run.started))"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(Array(visible.prefix(4))) { source in
                    SillageField(title: source.name, symbol: sourceIcon(source.kind),
                                 detail: sourceSummary(source), keepsDetailVisible: true)
                    if source.id != visible.prefix(4).last?.id { Divider() }
                }
                if visible.count > 4 {
                    Button(t("+ \(visible.count - 4) sources", "+ \(visible.count - 4) sources")) { page = .sources }
                        .buttonStyle(.link)
                }
                if let preview = model.lastPreview {
                    let scanned = preview.sources.filter(\.issues.isEmpty)
                    let present = scanned.reduce(0) { $0 + $1.available }.formatted(.number.locale(locale))
                    let saved = scanned.reduce(0) { $0 + $1.saved }.formatted(.number.locale(locale))
                    let missing = preview.sources.reduce(0) { $0 + $1.missing }
                    DisclosureGroup(t("Résultat de l’analyse", "Scan Results")) {
                        VStack(alignment: .leading, spacing: 5) {
                            if let name = model.lastPreviewDestinationName {
                                Text("\(name) · \(formatShort(preview.inspected))").foregroundStyle(.secondary)
                            }
                            if !scanned.isEmpty {
                                Text(t("Sources analysées · \(present) en source · \(saved) en copie",
                                       "Scanned Sources · \(present) at Source · \(saved) in Backup"))
                            }
                            if missing > 0 {
                                Text(t("Éléments absents : \(missing)", "Missing Items: \(missing)"))
                            }
                            ForEach(preview.sources) { source in
                                let available = source.available.formatted(.number.locale(locale))
                                let saved = source.saved.formatted(.number.locale(locale))
                                LabeledContent(source.sourceName, value: source.issues.isEmpty ? "\(available) / \(saved)"
                                               : t("Non analysée", "Not Scanned"))
                                if let issue = source.issues.first {
                                    Text(issue).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .font(.caption)
                        .padding(.top, 5)
                    }
                    .font(.callout)
                }
                Button(t("Actualiser les écarts", "Refresh Differences")) { model.scanSources() }
                    .buttonStyle(.link)
                    .disabled(!canBackUp || model.operation != nil || preparingBackup)
                    .accessibilityIdentifier("refreshSourceDifferences")
            }
        }
    }

    private func sourceSummary(_ source: BackupSource) -> String {
        guard source.enabled else { return t("Désactivée", "Disabled") }
        guard let run = activeRestorableRuns.first else { return t("Configurée", "Configured") }
        if run.failures?.contains(where: { $0.sourceID == source.id }) == true {
            return t("À vérifier", "Needs Review")
        }
        guard let counts = run.metrics?.sourceCounts else { return t("Couverture inconnue", "Coverage Unknown") }
        guard let count = counts[source.id], count > 0 else { return t("0 élément", "0 items") }
        return count == 1 ? t("1 élément", "1 item")
            : t("\(count.formatted(.number.locale(locale))) éléments", "\(count.formatted(.number.locale(locale))) items")
    }

    private var overviewDestinations: some View {
        SillagePanel(minimumHeight: 165) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SillageHeading(title: t("Destinations", "Destinations"))
                    Spacer(minLength: 0)
                    overviewLink(.destinations)
                }
                if model.destinations.isEmpty {
                    Text(t("Aucune destination configurée.", "No destinations configured."))
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                    Button(t("Ajouter…", "Add…")) { editor = .destination(nil) }.buttonStyle(.link)
                }
                ForEach(Array(model.destinations.prefix(3))) { destination in
                    let last = activeRestorableRuns.first { $0.destinationID == destination.id }
                    SillageField(title: destination.name,
                                 symbol: destination.cloud == nil ? "externaldrive" : "cloud",
                                 detail: !destination.enabled ? t("Désactivée", "Disabled") :
                                    last.map { formatShort($0.started) } ?? t("Aucune copie", "No Backup Yet"))
                    if destination.id != model.destinations.prefix(3).last?.id { Divider() }
                }
                if let run = activeRestorableRuns.first, run.bytes > 0 {
                    Text(t("\(bytes(run.bytes)) dans la dernière sauvegarde",
                           "\(bytes(run.bytes)) in the latest backup"))
                    .font(.caption).foregroundStyle(.secondary).padding(.top, 5)
                }
                if model.destinations.contains(where: \.encrypted) {
                    Label(t("Archives chiffrées", "Encrypted archives"), systemImage: "lock")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var overviewPlan: some View {
        SillagePanel(minimumHeight: 165) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SillageHeading(title: t("Planification", "Schedule"), symbol: "calendar")
                    Spacer(minLength: 0)
                    Button(t("Configurer…", "Configure…")) { editor = .schedule }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityLabel(t("Configurer la planification", "Configure Backup Schedule"))
                }
                SillageField(title: t("Prochaine copie", "Next backup"),
                             detail: model.nextRun.map(formatShort) ?? t("Non planifiée", "Not scheduled"))
                Divider()
                SillageField(title: t("Récurrence", "Recurrence"),
                             detail: frequencyTitle(model.plan.frequency, french: model.isFrench))
                if model.plan.frequency != .manual {
                    Divider()
                    SillageField(title: t("Horaire", "Start time"),
                                 detail: scheduleTime(model.plan, french: model.isFrench))
                    if model.plan.frequency == .weekly {
                        Divider()
                        SillageField(title: t("Jour", "Day"),
                                     detail: scheduleWeekdays(french: model.isFrench)[min(max(model.plan.weekday, 1), 7) - 1].capitalized)
                    }
                }
            }
        }
    }

    private func overviewLink(_ target: SillagePage) -> some View {
        Button {
            page = target
        } label: {
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .padding(5)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .help(target.title(model.isFrench))
        .accessibilityLabel(target.title(model.isFrench))
    }

    private var historyPage: some View {
        VStack(alignment: .leading, spacing: 15) {
            SillagePageTitle(title: page.title(model.isFrench), detail: nil) {
                Button(t("Sauvegarder maintenant", "Back Up Now"), action: { begin() })
                    .buttonStyle(.borderedProminent)
                    .disabled(model.operation != nil || preparingBackup || !canBackUp)
            }
            SillagePanel {
                activityRows(model.runs)
            }
            if let latest = activeRestorableRuns.first {
                historySummary(latest)
            }
        }
    }

    private func historySummary(_ latest: BackupRun) -> some View {
        let history = activeRestorableRuns
        let weekdays = Dictionary(grouping: history, by: { Calendar.current.component(.weekday, from: $0.started) })
        let busiest = weekdays.values.max { left, right in
            left.reduce(0) { $0 + $1.copied } < right.reduce(0) { $0 + $1.copied }
        }?.first?.started
        let largest = history.prefix(20).compactMap { $0.metrics?.largestFile }.max()
        return SillagePanel {
            VStack(alignment: .leading, spacing: 7) {
                SillageHeading(title: t("Bilan des sauvegardes", "Backup Summary"))
                if let earliest = history.last {
                    SillageField(title: t("Première version disponible", "Earliest Available Version"),
                                 detail: format(earliest.started))
                }
                if let busiest {
                    SillageField(title: t("Jour le plus actif", "Busiest Weekday"),
                                 detail: busiest.formatted(.dateTime.weekday(.wide).locale(locale)))
                }
                if let largest, largest > 0 {
                    SillageField(title: t("Plus gros fichier récent", "Largest Recent File"), detail: bytes(largest))
                }
                if let oldest = latest.metrics?.oldestPhoto {
                    SillageField(title: t("Plus ancien média de la photothèque", "Oldest Photo Library Item"),
                                 detail: oldest.formatted(.dateTime.day().month().year().locale(locale)))
                }
                SillageField(title: t("Éléments copiés dans l’historique", "Items Copied in History"),
                             detail: history.reduce(0) { $0 + $1.copied }.formatted(.number.locale(locale)))
            }
        }
    }

    @ViewBuilder
    private func activityRows(_ runs: [BackupRun]) -> some View {
        if runs.isEmpty {
            SillageEmpty(symbol: "clock", text: t("Aucune sauvegarde pour le moment.", "No backups yet."))
        } else {
            Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 10) {
                GridRow {
                    gridCell(t("Date", "Date"), secondary: true)
                    gridCell(t("Destination", "Destination"), secondary: true)
                    gridCell(t("Éléments copiés", "Items copied"), secondary: true)
                    gridCell(t("État", "Status"), secondary: true)
                    Color.clear.frame(width: 20, height: 1)
                }
                ForEach(runs, id: \.id) { run in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        gridCell(format(run.started))
                        gridCell(run.destinationName + (run.isTrash == true ? " · " + t("Corbeille", "Trash") : ""))
                        gridCell(run.copied.formatted(.number.locale(locale))).monospacedDigit()
                        VStack(alignment: .leading, spacing: 3) {
                            status(for: run.status).lineLimit(1)
                            if run.status == .partial, let summary = issueSummary(for: run) {
                                Text(summary).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if [.partial, .failed, .stopped].contains(run.status) {
                            reportButton(for: run)
                        } else {
                            Button {
                                runDetails = SillageRunDetails(run: run)
                            } label: {
                                Image(systemName: "info.circle")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                            .help(t("Détails de la sauvegarde", "Backup Details"))
                            .accessibilityLabel(t("Détails de la sauvegarde du \(format(run.started)) · \(run.destinationName)",
                                                  "Backup Details for \(format(run.started)) · \(run.destinationName)"))
                        }
                    }
                }
            }
            .font(.callout)
        }
    }

    private func reportButton(for run: BackupRun) -> some View {
        Button(t("Voir le rapport", "View Report")) {
            runDetails = SillageRunDetails(run: run)
        }
        .buttonStyle(.link)
        .accessibilityLabel(t("Voir le rapport du \(format(run.started)) · \(run.destinationName)",
                              "View Report for \(format(run.started)) · \(run.destinationName)"))
    }

    private func issueSummary(for run: BackupRun) -> String? {
        if let failures = run.failures, !failures.isEmpty, failures.allSatisfy({ $0.path != nil }) {
            if failures.count == 1 { return t("1 élément à vérifier", "1 item to review") }
            return t("\(failures.count) éléments à vérifier", "\(failures.count) items to review")
        }
        if run.issues.count == 1 { return t("1 point à vérifier", "1 issue to review") }
        if !run.issues.isEmpty { return t("\(run.issues.count) points à vérifier", "\(run.issues.count) issues to review") }
        return nil
    }

    private func gridCell(_ label: String, secondary: Bool = false) -> some View {
        Text(label)
            .lineLimit(1)
            .foregroundStyle(secondary ? Color.secondary : Color.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accountsPage: some View {
        VStack(alignment: .leading, spacing: 16) {
            SillagePageTitle(title: page.title(model.isFrench), detail: nil) { EmptyView() }
            SillagePanel(accented: true) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 14) {
                        SillageEntryRow(name: "iCloud", symbol: "icloud",
                                        detail: t("Compte Apple configuré sur ce Mac.", "Apple Account set up on this Mac."))
                        Spacer()
                        Button(t("Configurer iCloud…", "Set Up iCloud…")) { editor = .iCloud }
                            .buttonStyle(.borderedProminent)
                    }
                    Text(t("\(sauviloICloudKinds.count) catégories natives : Photos, fichiers iCloud Drive autorisés, Contacts, Calendriers, Rappels, Notes et Mail accessibles. Les autres catégories proposent des assistants d’export et des limites distinctes.",
                           "\(sauviloICloudKinds.count) native categories: accessible Photos, authorized iCloud Drive files, Contacts, Calendars, Reminders, Notes and Mail. Other categories have guided exports and separate limitations."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(t("Couverture iCloud…", "iCloud Coverage…")) { editor = .iCloudCoverage }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("showICloudCoverage")
                    let enabled = sauviloICloudKinds.filter { kind in
                        model.sources.contains { source in source.enabled && representsICloud(source, kind: kind) }
                    }
                    if !enabled.isEmpty {
                        Text(enabled.map { iCloudCategoryTitle($0, french: model.isFrench) }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                    }
                    ForEach(model.sources.filter { $0.kind == .icloudDrive && $0.enabled && !$0.path.isEmpty }) { source in
                        Text(t("Dossier configuré : \(source.path)", "Configured Folder: \(source.path)"))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(source.path)
                    }
                    Divider()
                    accountSourceRow(kind: .contacts, name: t("Contacts iCloud", "iCloud Contacts"),
                                     detail: t("Choisir le compte qui contient vos contacts iCloud.", "Choose the account containing your iCloud contacts."))
                    Divider()
                    accountSourceRow(kind: .calendars, name: t("Calendriers iCloud", "iCloud Calendars"),
                                     detail: t("Choisir le compte qui contient vos calendriers iCloud.", "Choose the account containing your iCloud calendars."))
                    Divider()
                    accountSourceRow(kind: .reminders, name: t("Rappels iCloud", "iCloud Reminders"),
                                     detail: t("Exporter les listes et champs accessibles via EventKit.", "Export lists and fields available through EventKit."))
                    Divider()
                    accountSourceRow(kind: .notes, name: "Notes iCloud",
                                     detail: t("Lire les comptes autorisés dans Notes ; les limites figurent au rapport.", "Read authorized Notes accounts; limitations are listed in the report."))
                    Divider()
                    accountSourceRow(kind: .mail, name: "Mail iCloud",
                                     detail: t("Lire les comptes choisis dans Mail et signaler les éléments non téléchargés.", "Read selected Mail accounts and report items that have not downloaded."))
                    Divider()
                    accountSourceRow(kind: .safariBookmarks, name: t("Signets Safari", "Safari Bookmarks"),
                                     detail: t("Autoriser Bookmarks.plist ; sauvegarde des signets uniquement.", "Authorize Bookmarks.plist; backs up bookmarks only."))
                    Divider()
                    accountSourceRow(kind: .icloudMail, name: t("Mail — export manuel", "Mail — Manual Export"),
                                     detail: t("Sauvegarder une boîte aux lettres exportée depuis Mail.",
                                               "Back up a mailbox exported from Mail."))
                }
            }
            SillagePanel {
                VStack(alignment: .leading, spacing: 11) {
                    SillageHeading(title: "Google")
                    accountSourceRow(kind: .gmail, name: "Gmail",
                                     detail: t("Sauvegarder les messages via une connexion Google en lecture seule.",
                                               "Back up email through a read-only Google connection."))
                    Divider()
                    accountSourceRow(kind: .googleDrive, name: "Google Drive",
                                     detail: t("Sauvegarder des fichiers et dossiers de votre espace Drive.",
                                               "Back up files and folders from your Drive."))
                }
            }
            SillagePanel {
                VStack(alignment: .leading, spacing: 11) {
                    SillageHeading(title: t("Autres services", "Other Services"))
                    accountSourceRow(kind: .amazonS3, name: "Amazon S3",
                                     detail: t("Sauvegarder les objets accessibles d’un compartiment.",
                                               "Back up accessible objects in a bucket."))
                    Divider()
                    accountSourceRow(kind: .exportArchive, name: t("Exports et archives", "Exports and Archives"),
                                     detail: t("Google Photos, Amazon Photos et autres données exportées.",
                                               "Google Photos, Amazon Photos, and other exported data."))
                }
            }
            HStack {
                Button(t("Ouvrir les sources", "Open Sources")) { page = .sources }
                Button(t("Ouvrir les destinations", "Open Destinations")) { page = .destinations }
            }
        }
    }

    private func accountSourceRow(kind: SourceKind, name: String, detail: String) -> some View {
        let existing = model.sources.first { $0.kind == kind && (!([.contacts, .calendars, .reminders, .notes, .mail].contains(kind)) || $0.appleAccountOnly == true) }
            ?? model.sources.first { $0.kind == kind }
        return HStack(spacing: 14) {
            SillageEntryRow(name: name, symbol: sourceIcon(kind), detail: detail)
            Spacer(minLength: 10)
            Button(existing != nil ? t("Configurer…", "Configure…") : accountAction(kind)) {
                if let existing { editor = .source(existing) }
                else { editor = .addAccountSource(kind) }
            }
        }
    }

    private func configureAccountSource(_ kind: SourceKind) {
        let existing = model.sources.first { $0.kind == kind && $0.appleAccountOnly == true }
            ?? model.sources.first { $0.kind == kind }
        editor = existing.map(SillageEditor.source) ?? .addAccountSource(kind)
    }

    private func accountAction(_ kind: SourceKind) -> String {
        if kind == .icloudMail || kind == .exportArchive {
            return t("Ajouter un export…", "Add an Export…")
        }
        return t("Configurer…", "Set Up…")
    }

    private var sourcePage: some View {
        VStack(alignment: .leading, spacing: 15) {
            SillagePageTitle(title: page.title(model.isFrench), detail: nil) {
                Button {
                    page = .accounts
                } label: {
                    Label(t("Comptes et accès", "Accounts & Access"), systemImage: "person.crop.circle")
                }
                .buttonStyle(.bordered)
                Button {
                    editor = .source(nil)
                } label: {
                    Label(t("Ajouter une source…", "Add Source…"), systemImage: "plus")
                }.buttonStyle(.borderedProminent)
            }
            SillagePanel {
                if model.sources.isEmpty {
                    SillageEmpty(symbol: "externaldrive.badge.icloud",
                                 text: t("Aucune source configurée.", "No sources configured."))
                } else {
                    VStack(spacing: 10) {
                        ForEach($model.sources) { $source in
                            HStack {
                                SillageEntryRow(name: source.name, symbol: sourceIcon(source.kind),
                                                detail: sourceDetail(source))
                                Spacer(minLength: 15)
                                Toggle(t("Activer", "Enable"), isOn: $source.enabled).labelsHidden()
                                    .toggleStyle(.switch)
                                    .accessibilityLabel(t("Activer \(source.name)", "Enable \(source.name)"))
                                Button(t("Configurer…", "Configure…")) { editor = .source(source) }
                                Menu {
                                    if let value = source.exportCategory, let category = ICloudCoverageCategory(rawValue: value) {
                                        Button(source.exportedAt == nil ? t("Revoir le dossier guidé…", "Review the Guided Folder…") : t("Actualiser l’export…", "Refresh Export…")) {
                                            editor = .guidedExport(category, source)
                                        }
                                    }
                                    Button(t("Retirer la source…", "Remove Source…"), role: .destructive) {
                                        deleteSource = source
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .accessibilityLabel(t("Actions de la source", "Source actions"))
                            }
                            if source.id != model.sources.last?.id { Divider() }
                        }
                    }
                }
            }
            HStack {
                Button(t("Estimer le volume à sauvegarder", "Estimate Backup Size")) { model.estimate() }
                    .disabled(model.operation != nil || !model.sources.contains(where: \.enabled))
                Spacer()
            }
        }
    }

    private var destinationPage: some View {
        VStack(alignment: .leading, spacing: 15) {
            SillagePageTitle(title: page.title(model.isFrench), detail: nil) {
                Button {
                    editor = .destination(nil)
                } label: {
                    Label(t("Ajouter une destination…", "Add Destination…"), systemImage: "plus")
                }.buttonStyle(.borderedProminent)
            }
            SillagePanel {
                if model.destinations.isEmpty {
                    SillageEmpty(symbol: "externaldrive",
                                 text: t("Aucune destination configurée.", "No destinations configured."))
                } else {
                    VStack(spacing: 10) {
                        ForEach($model.destinations) { $destination in
                            HStack {
                                SillageEntryRow(name: destination.name,
                                                symbol: destination.cloud == nil ? "externaldrive" : "cloud",
                                                detail: destinationDetail(destination))
                                Spacer(minLength: 12)
                                if destination.encrypted {
                                    Image(systemName: "lock").foregroundStyle(.secondary)
                                        .help(t("Archives chiffrées", "Encrypted archives"))
                                }
                                Toggle(t("Activer", "Enable"), isOn: $destination.enabled).labelsHidden()
                                    .toggleStyle(.switch)
                                    .accessibilityLabel(t("Activer \(destination.name)", "Enable \(destination.name)"))
                                Button(t("Configurer…", "Configure…")) { editor = .destination(destination) }
                                Menu {
                                    if hasLocalFolder(destination) {
                                        Button {
                                            model.revealDestination(destination)
                                        } label: {
                                            Label(t("Ouvrir dans le Finder", "Open in Finder"), systemImage: "folder")
                                        }
                                    }
                                    Button(t("Sauvegarder ici", "Back Up Here")) { begin(destinationID: destination.id) }
                                        .disabled(!destination.enabled || model.operation != nil || preparingBackup)
                                    Button(t("Importer les sauvegardes…", "Import Backups…")) {
                                        model.importCatalog(for: destination)
                                    }
                                    .disabled(model.operation != nil)
                                    Button(t("Retirer la destination…", "Remove Destination…"), role: .destructive) {
                                        deleteDestination = destination
                                    }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .accessibilityLabel(t("Actions de la destination", "Destination actions"))
                            }
                            if destination.id != model.destinations.last?.id { Divider() }
                        }
                    }
                }
            }
        }
    }

    private var settingsPage: some View {
        VStack(alignment: .leading, spacing: 15) {
            SillagePageTitle(title: page.title(model.isFrench), detail: nil) { EmptyView() }
            SillagePanel {
                VStack(alignment: .leading, spacing: 12) {
                    SillageHeading(title: t("Langue", "Language"), symbol: "globe")
                    Picker(t("Interface", "Interface"), selection: $model.language) {
                        Text(t("Langue du système", "System language")).tag(Language.system)
                        Text("Français").tag(Language.fr)
                        Text("English").tag(Language.en)
                    }
                    .pickerStyle(.segmented)
                }.frame(maxWidth: 710, alignment: .leading)
            }
            SillagePanel {
                VStack(alignment: .leading, spacing: 12) {
                    SillageHeading(title: t("Démarrage", "Startup"), symbol: "power")
                    Toggle(t("Ouvrir Sauvilo à la connexion", "Open Sauvilo at Login"),
                           isOn: Binding(get: { model.runsAtLogin }, set: { model.setLaunchAtLogin($0) }))
                }.frame(maxWidth: 710, alignment: .leading)
            }
            SillagePanel {
                VStack(alignment: .leading, spacing: 13) {
                    SillageHeading(title: t("Règles de sauvegarde", "Backup Rules"), symbol: "calendar")
                    SillagePlanFields(plan: $model.plan, french: model.isFrench)
                }.frame(maxWidth: 710, alignment: .leading)
            }
        }
    }

    private var restorableRuns: [BackupRun] {
        model.runs.filter { [.verified, .completed, .partial].contains($0.status) }
    }

    private var activeRestorableRuns: [BackupRun] {
        restorableRuns.filter { $0.isTrash != true }
    }

    private var availableRuns: [BackupRun] {
        guard let selectedDay else { return restorableRuns }
        return restorableRuns.filter { Calendar.current.isDate($0.started, inSameDayAs: selectedDay) }
    }

    private var runForRestore: BackupRun? {
        availableRuns.first { $0.id == selectedRunID } ?? availableRuns.first(where: { $0.isTrash != true }) ?? availableRuns.first
    }

    private var restorePage: some View {
        VStack(alignment: .leading, spacing: 15) {
            SillagePageTitle(title: t("Restaurer des fichiers", "Restore Files"), detail: nil) {
                if selectedDay != nil {
                    Button(t("Toutes les dates", "All Dates")) {
                        selectedRunID = runForRestore?.id
                        selectedDay = nil
                    }
                }
            }
            SillagePanel {
                if let run = runForRestore {
                    RestoreContents(model: model, run: run, availableRuns: availableRuns, context: restoreContext,
                                    selectRun: { selectedRunID = $0 }, openDestinations: { page = .destinations },
                                    reveal: canRevealBackup(run) ? { model.revealBackup(run) } : nil) { items in
                        if let folder = selectFileDirectory(title: t("Destination de restauration", "Restore Destination"),
                                                            prompt: t("Restaurer ici", "Restore Here"), canCreate: true) {
                            model.restore(items, from: run, to: folder, includeDescendants: false)
                        }
                    }
                    .id(restorePresentationID)
                } else {
                    VStack(spacing: 2) {
                        SillageEmpty(symbol: "clock.arrow.circlepath",
                                     text: t("Aucune sauvegarde disponible à la restauration.",
                                             "No backup is available to restore."))
                        Button(t("Ouvrir les destinations…", "Open Destinations…")) { page = .destinations }
                            .buttonStyle(.link)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func showBrowser(day: Date? = nil, run: BackupRun? = nil) {
        browserDay = day
        browserRunID = run?.id
        page = .browser
    }

    private func showRestore(day: Date? = nil, run: BackupRun? = nil, context: BackupRestoreContext? = nil) {
        selectedDay = day
        selectedRunID = run?.id
        restoreContext = context
        restorePresentationID = UUID()
        page = .restore
    }

    private func status(for status: RunStatus) -> some View {
        let label: (String, String, Color)
        switch status {
        case .verified: label = (t("Vérifiée", "Verified"), "checkmark.circle.fill", .green)
        case .completed: label = (t("Terminée", "Completed"), "checkmark.circle", .secondary)
        case .partial: label = (t("Partielle", "Partial"), "exclamationmark.circle.fill", .orange)
        case .failed: label = (t("Échec", "Failed"), "exclamationmark.circle.fill", .red)
        case .stopped: label = (t("Arrêtée", "Stopped"), "stop.circle", .secondary)
        }
        return SillageStatus(title: label.0, symbol: label.1, tone: label.2)
    }

    private func details(for run: BackupRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(t("Détails de la sauvegarde", "Backup Details")).font(.title2.weight(.semibold))
                Spacer()
                status(for: run.status)
            }
            if run.isTrash == true {
                Label(t("Corbeille datée · éléments retirés de la source", "Dated Trash · Items Removed from the Source"), systemImage: "trash")
                    .font(.callout).foregroundStyle(.orange)
            }
            SillageField(title: t("Date", "Date"), detail: format(run.started))
            SillageField(title: t("Destination", "Destination"), detail: run.destinationName)
            if canRevealBackup(run) {
                revealBackupButton(run).buttonStyle(.link)
            }
            SillageField(title: t("Mode", "Mode"), detail: modeTitle(run.mode, french: model.isFrench))
            SillageField(title: t("Éléments copiés", "Items copied"),
                         detail: "\(run.copied.formatted()) / \(run.total.formatted())")
            SillageField(title: t("Taille de la sauvegarde", "Backup Size"), detail: bytes(run.bytes))
            if let metrics = run.metrics {
                SillageField(title: t("Volume copié", "Data Copied"), detail: bytes(metrics.transferredBytes))
                let durations = [metrics.scanTime, metrics.copyTime, metrics.verifyTime].map {
                    Int($0.rounded()).formatted(.number.locale(locale)) + " s"
                }
                SillageField(title: t("Analyse · Copie · Vérification", "Scan · Copy · Verification"),
                             detail: durations.joined(separator: " · "))
            }
            if let finished = run.finished {
                SillageField(title: t("Durée", "Duration"),
                             detail: max(0, Int(finished.timeIntervalSince(run.started))).formatted(.number.locale(locale)) + " s")
            }
            if let scopeNotes = run.scopeNotes, !scopeNotes.isEmpty {
                SillageHeading(title: t("Périmètre et date des exports", "Export Scope and Dates"), symbol: "info.circle")
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(scopeNotes.enumerated()), id: \.offset) { _, note in
                            Text(note).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 110)
            }
            if !run.issues.isEmpty {
                SillageHeading(title: t("Éléments à vérifier", "Items to Review"), symbol: "exclamationmark.circle")
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(run.issues.enumerated()), id: \.offset) { _, issue in
                            Text(issue).font(.callout).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 150)
            }
            HStack {
                if restorableRuns.contains(where: { $0.id == run.id }) {
                    Button(t("Parcourir les fichiers", "Browse Files")) {
                        runDetails = nil
                        showBrowser(run: run)
                    }
                    Menu(t("Vérifier", "Verify")) {
                        Button(t("Rapide · existence et taille", "Quick · Existence and Size")) {
                            runDetails = nil
                            model.verify(run, mode: .quick)
                        }
                        Button(t("Complète · empreintes SHA-256", "Full · SHA-256 Checksums")) {
                            runDetails = nil
                            model.verify(run, mode: .full)
                        }
                        Button(t("Test de restauration sur échantillon", "Sample Restore Test")) {
                            runDetails = nil
                            model.verify(run, mode: .sample)
                        }
                    }
                    .disabled(model.operation != nil)
                    .accessibilityIdentifier("backupVerification")
                }
                if [.partial, .failed, .stopped].contains(run.status) {
                    Button(t("Relancer", "Retry")) {
                        runDetails = nil
                        begin(destinationID: run.destinationID)
                    }.disabled(model.operation != nil)
                }
                Spacer()
                Button(t("Fermer", "Close")) { runDetails = nil }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 8)
        }
        .padding(22)
        .frame(width: 530)
    }

    private func backupConfirmation(_ review: SillageBackupReview) -> some View {
        SillageBackupPreviewSheet(model: model, destinations: review.destinations) {
            backupReview = nil
        }
    }

    private func begin(destinationID: UUID? = nil) {
        guard !preparingBackup, model.operation == nil else { return }
        preparingBackup = true
        preflightTask = Task {
            defer { preparingBackup = false; preflightTask = nil }
            do {
                let destinations = try await model.previewBackups(destinationID: destinationID)
                try Task.checkCancellation()
                backupReview = SillageBackupReview(destinations: destinations)
            } catch is CancellationError {
            } catch {
                localMessage = error.localizedDescription
            }
        }
    }

    private var locale: Locale { Locale(identifier: model.isFrench ? "fr_FR" : "en_US") }

    private func format(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(locale))
    }

    private func relativeAge(of date: Date, at reference: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        let calendar = Calendar.current
        let difference = calendar.dateComponents([.day], from: calendar.startOfDay(for: reference),
                                                 to: calendar.startOfDay(for: date))
        return formatter.localizedString(from: difference)
    }

    private func formatShort(_ date: Date) -> String {
        let time = date.formatted(.dateTime.hour().minute().locale(locale))
        if Calendar.current.isDateInToday(date) { return t("Aujourd’hui à \(time)", "Today at \(time)") }
        if Calendar.current.isDateInTomorrow(date) { return t("Demain à \(time)", "Tomorrow at \(time)") }
        return format(date)
    }

    private func bytes(_ count: Int64) -> String {
        count.formatted(.byteCount(style: .file).locale(locale))
    }

    private func sourceDetail(_ source: BackupSource) -> String {
        if let cloud = source.cloud {
            if source.kind == .gmail { return t("Compte Google · Lecture seule", "Google Account · Read only") }
            return cloud.location
        }
        if let exported = source.exportedAt {
            let age = Calendar.current.dateComponents([.day], from: exported, to: Date()).day ?? 0
            let label = t("Export statique du \(formatShort(exported))", "Static Export from \(formatShort(exported))")
            return label + (age >= max(1, model.plan.notifyAfterDays) ? t(" · à actualiser dans l’app d’origine", " · Refresh in the Original App") : "") + " · " + source.path
        }
        return source.path.isEmpty ? sourceKind(source.kind, french: model.isFrench) : source.path
    }

    private func destinationDetail(_ destination: BackupDestination) -> String {
        if let cloud = destination.cloud { return cloud.location }
        return destination.path
    }

    private func hasLocalFolder(_ destination: BackupDestination) -> Bool {
        destination.cloud == nil && !destination.path.isEmpty
    }

    private func canRevealBackup(_ run: BackupRun) -> Bool {
        [.verified, .completed, .partial].contains(run.status) &&
            model.destinations.contains { $0.id == run.destinationID && hasLocalFolder($0) }
    }

    private func revealBackupButton(_ run: BackupRun) -> some View {
        Button {
            model.revealBackup(run)
        } label: {
            Label(t("Ouvrir dans le Finder", "Open in Finder"), systemImage: "folder")
        }
    }
}

private enum SillageEditor: Identifiable {
    case source(BackupSource?)
    case addAccountSource(SourceKind)
    case protectedExport
    case iCloud
    case iCloudCoverage
    case guidedExport(ICloudCoverageCategory, BackupSource?)
    case destination(BackupDestination?)
    case schedule

    var id: String {
        switch self {
        case .source(let source): "source-\(source?.id.uuidString ?? "new")"
        case .addAccountSource(let kind): "account-source-\(kind.rawValue)"
        case .protectedExport: "protected-export"
        case .iCloud: "icloud-setup"
        case .iCloudCoverage: "icloud-coverage"
        case .guidedExport(let category, let source): "guided-export-\(category.rawValue)-\(source?.id.uuidString ?? "new")"
        case .destination(let destination): "destination-\(destination?.id.uuidString ?? "new")"
        case .schedule: "backup-schedule"
        }
    }
}

private struct SillageRunDetails: Identifiable {
    let run: BackupRun
    var id: UUID { run.id }
}

private struct SillageBackupReview: Identifiable {
    let id = UUID()
    let destinations: [DestinationBackupPreview]
}

private struct SillageEntryRow: View {
    let name: String
    let symbol: String
    let detail: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.body.weight(.medium)).lineLimit(1)
                if !detail.isEmpty {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(detail)
                }
            }
        } icon: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 25)
        }
    }
}

private struct SillageEmpty: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 9) {
            Image(systemName: symbol).font(.system(size: 24)).accessibilityHidden(true)
            Text(text).font(.callout)
        }
        .foregroundStyle(.secondary)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
    }
}

private func sourceKind(_ kind: SourceKind, french: Bool) -> String {
    switch kind {
    case .folder: french ? "Dossier du Mac" : "Mac Folder"
    case .icloudDrive: "iCloud Drive"
    case .photos: "Photos"
    case .contacts: french ? "Contacts" : "Contacts"
    case .calendars: french ? "Calendriers" : "Calendars"
    case .reminders: french ? "Rappels" : "Reminders"
    case .notes: "Notes"
    case .mail: french ? "Mail (comptes autorisés)" : "Mail (Authorized Accounts)"
    case .safariBookmarks: french ? "Signets Safari (fichier autorisé)" : "Safari Bookmarks (Authorized File)"
    case .googleDrive: "Google Drive"
    case .gmail: "Gmail"
    case .icloudMail: french ? "iCloud Mail (export)" : "iCloud Mail (Export)"
    case .amazonS3: "Amazon S3"
    case .exportArchive: french ? "Archive ou dossier d’exports" : "Archive or Exports Folder"
    }
}

private func sourceIcon(_ kind: SourceKind) -> String {
    switch kind {
    case .folder: "folder"
    case .icloudDrive, .googleDrive: "icloud"
    case .photos: "photo.on.rectangle"
    case .gmail, .icloudMail: "envelope"
    case .contacts: "person.crop.rectangle"
    case .calendars: "calendar"
    case .reminders: "checklist"
    case .notes: "note.text"
    case .mail: "envelope"
    case .safariBookmarks: "safari"
    case .amazonS3: "externaldrive.connected.to.line.below"
    case .exportArchive: "archivebox"
    }
}

let sauviloICloudKinds: [SourceKind] = [.photos, .icloudDrive, .contacts, .calendars, .reminders, .notes, .mail]

private func representsICloud(_ source: BackupSource, kind: SourceKind) -> Bool {
    source.kind == kind && (kind == .photos || kind == .icloudDrive || source.appleAccountOnly == true)
}

private func iCloudCategoryTitle(_ kind: SourceKind, french: Bool) -> String {
    switch kind {
    case .photos: "Photos iCloud"
    case .contacts: french ? "Contacts iCloud" : "iCloud Contacts"
    case .calendars: french ? "Calendriers iCloud" : "iCloud Calendars"
    case .reminders: french ? "Rappels iCloud" : "iCloud Reminders"
    case .notes: "Notes iCloud"
    case .mail: "Mail iCloud"
    default: sourceKind(kind, french: french)
    }
}

private enum ICloudSelectionMode {
    case all, custom
}

@MainActor
private struct SauviloICloudSetup: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let onSave: (Bool) -> Void

    @State private var mode: ICloudSelectionMode
    @State private var customKinds: Set<SourceKind>
    @State private var customDrivePath: String?
    @State private var allDrivePath: String?

    init(model: AppModel, onSave: @escaping (Bool) -> Void) {
        self.model = model
        self.onSave = onSave
        let configured = sauviloICloudKinds.filter { kind in
            model.sources.contains { representsICloud($0, kind: kind) }
        }
        let enabled = sauviloICloudKinds.filter { kind in
            model.sources.contains { $0.enabled && representsICloud($0, kind: kind) }
        }
        let selected = configured.isEmpty ? sauviloICloudKinds : enabled
        let configuredWholeDrive = model.iCloudDrivePath == model.iCloudDriveRootPath
        _mode = State(initialValue: selected == sauviloICloudKinds && configuredWholeDrive ? .all : .custom)
        _customKinds = State(initialValue: Set(selected))
        _customDrivePath = State(initialValue: model.iCloudDrivePath)
        _allDrivePath = State(initialValue: nil)
    }

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }

    private var selected: Set<SourceKind> {
        mode == .all ? Set(sauviloICloudKinds) : customKinds
    }

    private var drivePath: String? {
        mode == .all ? (allDrivePath ?? model.iCloudDriveRootPath) : (customDrivePath ?? model.iCloudDrivePath)
    }

    private var needsDestination: Bool {
        !selected.isEmpty && !model.destinations.contains(where: \.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(t("Configurer iCloud", "Set Up iCloud"), systemImage: "icloud")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Text(t("Sauvilo utilise le compte Apple configuré sur ce Mac. Pour activer la synchronisation, ouvrez Réglages Système → Compte Apple → iCloud.",
                           "Sauvilo uses the Apple Account set up on this Mac. To turn on syncing, open System Settings → Apple Account → iCloud."))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(t("Ouvrir Réglages Système", "Open System Settings")) {
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    Divider()
                    Text(t("Cette configuration couvre \(sauviloICloudKinds.count) catégories natives accessibles : Photos, fichiers Drive autorisés, Contacts, Calendriers, Rappels, Notes et Mail. Les réglages de synchronisation n’exposent pas automatiquement toutes les données privées.",
                           "This setup covers \(sauviloICloudKinds.count) accessible native categories: Photos, authorized Drive files, Contacts, Calendars, Reminders, Notes and Mail. Sync settings do not automatically expose every app’s private data."))
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Picker(t("Catégories prises en charge", "Supported Categories"), selection: $mode) {
                        Text(t("Sélectionner toutes les catégories prises en charge", "Select All Supported Categories")).tag(ICloudSelectionMode.all)
                        Text(t("Choisir les données", "Choose Data")).tag(ICloudSelectionMode.custom)
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    .accessibilityLabel(t("Données à inclure", "Data to Include"))

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(sauviloICloudKinds, id: \.self) { kind in
                            let label = iCloudCategoryTitle(kind, french: model.isFrench)
                            if mode == .all {
                                Label(label, systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.primary, Color.accentColor)
                            } else {
                                Toggle(label, isOn: Binding(get: { customKinds.contains(kind) }, set: { isOn in
                                    if isOn { customKinds.insert(kind) }
                                    else { customKinds.remove(kind) }
                                }))
                            }
                        }
                        if selected.contains(.icloudDrive) {
                            HStack(spacing: 10) {
                                Text(drivePath.map { path in
                                    path == model.iCloudDriveRootPath ? "iCloud Drive" : (path as NSString).lastPathComponent
                                } ?? t("iCloud Drive à sélectionner", "Choose iCloud Drive"))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .help(drivePath ?? "")
                                Spacer()
                                if mode == .custom || model.iCloudDriveRootPath == nil {
                                    Button(t("Choisir dans le Finder…", "Choose in Finder…"), action: chooseDrive)
                                }
                            }
                            if mode == .all && model.iCloudDriveRootPath == nil {
                                Text(t("Pour inclure le dossier iCloud Drive, sélectionnez-le dans la barre latérale du Finder. Les dossiers de documents propres aux apps peuvent nécessiter une autorisation séparée.",
                                       "To include the iCloud Drive folder, select it in Finder’s sidebar. App-specific document folders may require separate authorization."))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                    Text(t("macOS demandera les autorisations nécessaires. Consultez Couverture iCloud dans Comptes et accès pour les connecteurs, les assistants d’export et leurs limites ; seules les sources configurées et accessibles seront copiées.",
                           "macOS requests the required permissions. See iCloud Coverage in Accounts & Access for connectors, guided exports and their limitations; only configured, accessible sources will be copied."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.trailing, 3)
            }
            .scrollClipDisabled()
            .frame(height: 480)
            HStack {
                Spacer()
                Button(t("Annuler", "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(needsDestination ? t("Enregistrer et choisir une destination", "Save and Choose Destination")
                       : t("Enregistrer", "Save"), action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.contains(.icloudDrive) && drivePath == nil)
            }
        }
        .padding(24)
        .frame(width: 550)
        .onChange(of: mode) { oldMode, newMode in
            if oldMode == .all, newMode == .custom, customKinds.isEmpty {
                customKinds = Set(sauviloICloudKinds)
            }
        }
    }

    private func chooseDrive() {
        if let folder = selectFileDirectory(title: t("Sélectionner iCloud Drive", "Select iCloud Drive"),
                                            prompt: t("Choisir", "Choose")) {
            if mode == .all { allDrivePath = folder.path }
            else { customDrivePath = folder.path }
        }
    }

    private func save() {
        model.configureICloud(selected, drivePath: drivePath)
        dismiss()
        onSave(needsDestination)
    }
}

private func modeTitle(_ mode: BackupMode, french: Bool) -> String {
    switch mode {
    case .incremental: french ? "Incrémentiel" : "Incremental"
    case .full: french ? "Complet" : "Full"
    case .mirror: french ? "Miroir" : "Mirror"
    }
}

private func frequencyTitle(_ frequency: BackupFrequency, french: Bool) -> String {
    switch frequency {
    case .manual: french ? "Manuelle" : "Manual"
    case .hourly: french ? "Toutes les heures" : "Hourly"
    case .daily: french ? "Tous les jours" : "Daily"
    case .weekly: french ? "Toutes les semaines" : "Weekly"
    }
}

private func scheduleLocale(french: Bool) -> Locale {
    Locale(identifier: french ? "fr_FR" : "en_US")
}

private func scheduleWeekdays(french: Bool) -> [String] {
    let formatter = DateFormatter()
    formatter.locale = scheduleLocale(french: french)
    return formatter.weekdaySymbols
}

private func scheduleClock(_ plan: BackupPlan) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let hour = min(max(plan.hour, 0), 23)
    let minute = min(max(plan.minute, 0), 59)
    // Anchor the time picker away from a daylight-saving transition.
    return calendar.date(from: DateComponents(year: 2025, month: 1, day: 15, hour: hour, minute: minute)) ?? .now
}

private func scheduleTime(_ plan: BackupPlan, french: Bool) -> String {
    let locale = scheduleLocale(french: french)
    if plan.frequency == .hourly {
        let minute = plan.minute.formatted(.number.precision(.integerLength(2)).locale(locale))
        return french ? "À la minute \(minute)" : "At minute \(minute)"
    }
    return scheduleClock(plan).formatted(.dateTime.hour().minute().locale(locale))
}

@MainActor
private struct SillageScheduleEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BackupPlan
    @State private var openAtLogin: Bool

    init(model: AppModel) {
        self.model = model
        _draft = State(initialValue: model.plan)
        _openAtLogin = State(initialValue: model.runsAtLogin)
    }

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }

    private var enabledDestinations: [BackupDestination] {
        model.destinations.filter(\.enabled)
    }

    private var nextRun: Date? {
        let now = Date()
        if enabledDestinations.isEmpty { return draft.next(after: now) }
        return enabledDestinations.compactMap { ($0.planOverride ?? draft).next(after: now) }.min()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Label(t("Planifier les sauvegardes", "Schedule Backups"), systemImage: "calendar.badge.clock")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            SillageScheduleFields(plan: $draft, french: model.isFrench)
            Divider()
            let nextLabel = t("Prochaine sauvegarde", "Next backup")
            if let nextRun {
                let date = nextRun.formatted(.dateTime.weekday(.wide).day().month(.abbreviated).hour().minute()
                    .locale(scheduleLocale(french: model.isFrench)))
                LabeledContent(nextLabel, value: date)
                if enabledDestinations.isEmpty {
                    Text(t("Ajoutez une destination active pour lancer les sauvegardes planifiées.",
                           "Add an active destination to run scheduled backups."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                LabeledContent(nextLabel, value: t("Non planifiée", "Not scheduled"))
            }
            if enabledDestinations.contains(where: { $0.planOverride != nil }) {
                Text(t("Les destinations qui ont leur propre horaire suivent leur planification.",
                       "Destinations with a separate schedule follow their own timing."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if nextRun != nil {
                Toggle(t("Ouvrir Sauvilo à la connexion", "Open Sauvilo at Login"), isOn: $openAtLogin)
                Text(t("Pour lancer les sauvegardes prévues, laissez Sauvilo ouvert dans la barre des menus.",
                       "Keep Sauvilo running in the menu bar to start scheduled backups."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button(t("Annuler", "Cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(t("Enregistrer", "Save")) {
                    var plan = model.plan
                    plan.frequency = draft.frequency
                    plan.hour = draft.hour
                    plan.minute = draft.minute
                    plan.weekday = draft.weekday
                    plan.requireACPower = draft.requireACPower
                    plan.onlyWhenConnected = draft.onlyWhenConnected
                    plan.bandwidthMBps = draft.bandwidthMBps
                    if model.plan != plan { model.plan = plan }
                    if model.runsAtLogin != openAtLogin { model.setLaunchAtLogin(openAtLogin) }
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 475)
    }
}

private struct SillageScheduleFields: View {
    @Binding var plan: BackupPlan
    let french: Bool

    private func t(_ fr: String, _ en: String) -> String { french ? fr : en }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker(t("Récurrence", "Recurrence"), selection: $plan.frequency) {
                ForEach(BackupFrequency.allCases, id: \.self) { frequency in
                    Text(frequencyTitle(frequency, french: french)).tag(frequency)
                }
            }
            if plan.frequency == .weekly {
                Picker(t("Jour", "Day"), selection: $plan.weekday) {
                    ForEach(Array(scheduleWeekdays(french: french).enumerated()), id: \.offset) { index, day in
                        Text(day.capitalized).tag(index + 1)
                    }
                }
            }
            if plan.frequency == .daily || plan.frequency == .weekly {
                HStack {
                    Text(t("Heure de lancement", "Start time"))
                    Spacer()
                    DatePicker("", selection: time, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .accessibilityLabel(t("Heure de lancement", "Start time"))
                        .environment(\.locale, scheduleLocale(french: french))
                }
            }
            if plan.frequency == .hourly {
                Picker(t("Minute dans l’heure", "Minute of the hour"), selection: $plan.minute) {
                    ForEach(0..<60, id: \.self) { minute in
                        Text(minute.formatted(.number.precision(.integerLength(2)).locale(scheduleLocale(french: french))))
                            .tag(minute)
                    }
                }
            }
            Divider()
            Toggle(t("Lancer lorsque le disque est connecté", "Run When the Disk Is Connected"),
                   isOn: Binding(get: { plan.onlyWhenConnected ?? false }, set: { plan.onlyWhenConnected = $0 }))
            Toggle(t("Attendre l’alimentation secteur", "Wait for AC Power"),
                   isOn: Binding(get: { plan.requireACPower ?? false }, set: { plan.requireACPower = $0 }))
            HStack {
                Toggle(t("Limiter le débit", "Limit Transfer Speed"),
                       isOn: Binding(get: { (plan.bandwidthMBps ?? 0) > 0 }, set: { plan.bandwidthMBps = $0 ? 20 : nil }))
                if (plan.bandwidthMBps ?? 0) > 0 {
                    Stepper(value: Binding(get: { max(1, plan.bandwidthMBps ?? 20) },
                                           set: { plan.bandwidthMBps = $0 }), in: 1...1000) {
                        Text("\(plan.bandwidthMBps ?? 20) " + t("Mo/s", "MB/s"))
                            .monospacedDigit()
                    }
                    .frame(maxWidth: 180)
                }
            }
        }
    }

    private var time: Binding<Date> {
        Binding {
            scheduleClock(plan)
        } set: { date in
            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
            var updated = plan
            updated.hour = parts.hour ?? plan.hour
            updated.minute = parts.minute ?? plan.minute
            plan = updated
        }
    }
}

private struct SillagePlanFields: View {
    @Binding var plan: BackupPlan
    let french: Bool

    private func t(_ fr: String, _ en: String) -> String { french ? fr : en }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker(t("Mode", "Mode"), selection: $plan.mode) {
                ForEach(BackupMode.allCases, id: \.self) { mode in
                    Text(modeTitle(mode, french: french)).tag(mode)
                }
            }
            if plan.mode == .mirror {
                Label(t("Le miroir répercute les suppressions sur la destination. Un aperçu s’affichera avant l’exécution manuelle.",
                        "Mirror propagates deletions to the destination. A preview is shown before a manual run."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            SillageScheduleFields(plan: $plan, french: french)
            Toggle(t("Conserver toutes les versions (archive)", "Keep All Versions (Archive)"),
                   isOn: Binding(get: { plan.archivesAllVersions }, set: { plan.keepAllVersions = $0 }))
            Text(t("Les versions archivées restent disponibles jusqu’à leur retrait explicite.",
                   "Archived versions remain available until explicitly removed."))
                .font(.caption)
                .foregroundStyle(.secondary)
            if !plan.archivesAllVersions {
                Stepper(value: $plan.retentionDays, in: 1...3650) {
                    HStack {
                        Text(t("Conserver les versions", "Keep versions"))
                        Spacer()
                        Text(t("\(plan.retentionDays) jours", "\(plan.retentionDays) days"))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            Divider()
            Toggle(t("Vérifier l’intégrité des copies", "Verify the integrity of copies"), isOn: $plan.verify)
            Toggle(t("Libérer les téléchargements temporaires d’iCloud Drive",
                     "Release temporary downloads from iCloud Drive"), isOn: $plan.offload)
            Toggle(t("Afficher les alertes de sauvegarde", "Show backup alerts"), isOn: $plan.alerts)
            if plan.alerts {
                Stepper(value: $plan.notifyAfterDays, in: 1...365) {
                    HStack {
                        Text(t("Alerter après un délai sans sauvegarde", "Alert when a backup is overdue"))
                        Spacer()
                        Text(t("\(plan.notifyAfterDays) jours", "\(plan.notifyAfterDays) days"))
                            .foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
        }
    }

}

@MainActor
private struct SillageSourceEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let existing: BackupSource?
    @State private var source: BackupSource
    @State private var fields: SillageCloudFields
    @State private var error: String?
    @State private var validating = false
    @State private var validated = false
    @State private var appleAccounts: [AppleAccountOption] = []
    @State private var loadingAppleAccounts = false
    @State private var loadedAppleAccounts = false

    init(model: AppModel, existing: BackupSource?, initialKind: SourceKind = .folder, requiresEncryption: Bool = false) {
        self.model = model
        self.existing = existing
        let name = initialKind == .folder ? "" : sourceKind(initialKind, french: model.isFrench)
        var newSource = BackupSource(name: name, kind: initialKind)
        if requiresEncryption { newSource.requiresEncryptedDestination = true }
        if [.contacts, .calendars, .reminders, .notes, .mail].contains(initialKind) { newSource.appleAccountOnly = true }
        _source = State(initialValue: existing ?? newSource)
        _fields = State(initialValue: SillageCloudFields(configuration: existing?.cloud))
    }

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? t("Ajouter une source", "Add Source") : t("Modifier la source", "Edit Source"))
                .font(.title2.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Picker(t("Type de source", "Source type"), selection: $source.kind) {
                        ForEach(SourceKind.allCases, id: \.self) { kind in
                            Label(sourceKind(kind, french: model.isFrench), systemImage: sourceIcon(kind)).tag(kind)
                        }
                    }
                    .disabled(existing != nil)
                    TextField(t("Nom", "Name"), text: $source.name)
                    Toggle(t("Inclure cette source", "Include this source"), isOn: $source.enabled)
                    if source.kind == .safariBookmarks { safariBookmarkFields }
                    if needsFolder {
                        VStack(alignment: .leading, spacing: 7) {
                            HStack {
                                Text(source.path.isEmpty ? t("Aucun dossier sélectionné", "No folder selected") : source.path)
                                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    .help(source.path)
                                Spacer()
                                Button(isExport ? t("Choisir un export…", "Choose Export…") :
                                       t("Choisir un dossier…", "Choose Folder…")) {
                                    if let url = selectFileDirectory(title: t("Source de sauvegarde", "Backup Source"),
                                                                     prompt: t("Choisir", "Choose"),
                                                                     acceptsFiles: isExport) {
                                        source.path = url.path
                                        if source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            source.name = url.lastPathComponent
                                        }
                                    }
                                }
                            }
                            if source.kind == .folder {
                                helper(t("Vous pouvez choisir un dossier local ou un dossier fourni par Google Drive, Dropbox ou OneDrive dans le Finder.",
                                         "You can choose a local folder or a folder provided by Google Drive, Dropbox, or OneDrive in Finder."))
                            }
                            if source.kind == .icloudDrive {
                                helper(t("Sélectionnez iCloud Drive ou un dossier de celui-ci dans le Finder.",
                                         "Select iCloud Drive or a folder inside it in Finder."))
                            }
                            if source.kind == .exportArchive {
                                helper(t("Sélectionnez un fichier ou un dossier d’exports : Notes, Safari, Raccourcis, documents Apple, Google Takeout, Amazon Photos… Les fichiers choisis seront copiés tels quels.",
                                         "Select an exported file or folder: Notes, Safari, Shortcuts, Apple documents, Google Takeout, Amazon Photos… Selected files are copied as they are."))
                            } else if source.kind == .icloudMail {
                                helper(t("Dans Mail, sélectionnez une boîte du compte iCloud puis choisissez Boîte aux lettres → Exporter la boîte aux lettres. Sélectionnez l’export .mbox ici.",
                                         "In Mail, select a mailbox from the iCloud account and choose Mailbox → Export Mailbox. Select the .mbox export here."))
                            }
                        }
                    }
                    if isExport {
                        if let exported = source.exportedAt {
                            LabeledContent(t("Date de l’export conservée", "Preserved Export Date"), value: exported.formatted(date: .abbreviated, time: .shortened))
                            helper(t("Pour refaire l’export et confirmer sa date réelle, utilisez Actualiser l’export dans le menu de la source. Modifier ce dossier ne relance pas l’app d’origine.",
                                     "To repeat the export and confirm its actual date, use Refresh Export in the source menu. Changing this folder does not run the original app."))
                        }
                        Toggle(t("Exiger une destination chiffrée", "Require an Encrypted Destination"),
                               isOn: Binding(get: { source.requiresEncryptedDestination ?? false },
                                             set: { source.requiresEncryptedDestination = $0 }))
                            .accessibilityIdentifier("requireEncryptedDestination")
                        if source.requiresEncryptedDestination == true {
                            helper(t("La sauvegarde de cette source sera bloquée vers une destination non chiffrée. Pour un export Safari limité aux signets HTML, vous pouvez retirer cette exigence après avoir vérifié le contenu.",
                                     "Backing up this source to an unencrypted destination will be blocked. For a bookmarks-only Safari HTML export, you can remove this requirement after checking its contents."))
                        }
                    }
                    if source.kind == .photos { photoFields }
                    if [.contacts, .calendars, .reminders, .notes, .mail].contains(source.kind) { appleAccountFields }
                    if isCloud {
                        SillageCloudEditor(model: model, kind: cloudKind, forWriting: false,
                                           forGmail: source.kind == .gmail, fields: $fields)
                        HStack {
                            Button(t("Tester la connexion", "Test Connection"), action: validate)
                                .disabled(!fields.isComplete(for: cloudKind) || validating)
                            if validating { ProgressView().controlSize(.small) }
                            if validated {
                                SillageStatus(title: t("Connexion vérifiée", "Connected"),
                                              symbol: "checkmark.circle", tone: .green)
                            }
                        }
                    }
                    if supportsExclusions {
                        TextField(t("Exclusions", "Exclusions"), text: separated($source.exclusions))
                        helper(t("Séparez les noms ou chemins relatifs par des virgules.",
                                 "Separate names or relative paths with commas."))
                    }
                }.padding(.trailing, 2)
            }
            .scrollClipDisabled()
            .frame(maxHeight: 470)
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                Spacer()
                Button(t("Annuler", "Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("Enregistrer", "Save"), action: save).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || validating)
            }
        }
        .padding(23)
        .frame(width: 535)
        .onChange(of: source.kind) { oldKind, newKind in
            if source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                source.name == sourceKind(oldKind, french: model.isFrench) {
                source.name = sourceKind(newKind, french: model.isFrench)
            }
            source.path = newKind == .icloudDrive ? (model.iCloudDrivePath ?? "") : ""
            fields = SillageCloudFields(configuration: nil)
            error = nil
            validated = false
            source.appleContainerIDs = nil
            appleAccounts = []
            loadedAppleAccounts = false
        }
        .onChange(of: fields) { _, _ in validated = false }
    }

    private var safariBookmarkFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            SillageHeading(title: t("Signets Safari autorisés", "Authorized Safari Bookmarks"), symbol: "safari")
            helper(t("Choisissez explicitement le fichier Bookmarks.plist de Safari. Sauvilo en produira une copie HTML et JSON ; cet accès n’inclut ni l’historique, ni les mots de passe, ni toutes les données Safari.",
                     "Explicitly choose Safari’s Bookmarks.plist file. Sauvilo will produce HTML and JSON copies; this access does not include history, passwords or all Safari data."))
            Text(source.path.isEmpty ? t("Aucun fichier autorisé", "No Authorized File") : source.path)
                .font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle).help(source.path)
            Button(t("Autoriser Bookmarks.plist…", "Authorize Bookmarks.plist…")) {
                let panel = NSOpenPanel()
                panel.title = t("Autoriser les signets Safari", "Authorize Safari Bookmarks")
                panel.prompt = t("Autoriser ce fichier", "Authorize This File")
                panel.canChooseFiles = true
                panel.canChooseDirectories = false
                panel.allowsMultipleSelection = false
                panel.allowedContentTypes = [UTType(filenameExtension: "plist") ?? .data]
                panel.message = t("Dans la fenêtre de sélection, appuyez sur ⇧⌘G, saisissez ~/Library/Safari, puis choisissez Bookmarks.plist.",
                                  "In the selection window, press ⇧⌘G, enter ~/Library/Safari, then choose Bookmarks.plist.")
                if panel.runModal() == .OK, let url = panel.url {
                    guard url.lastPathComponent == "Bookmarks.plist" else {
                        error = t("Sélectionnez le fichier Bookmarks.plist de Safari.", "Select Safari’s Bookmarks.plist file.")
                        return
                    }
                    source.path = url.path
                    error = nil
                }
            }
            .accessibilityIdentifier("authorizeSafariBookmarks")
        }
    }

    private var appleAccountFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            SillageHeading(title: t("Comptes Apple et autres comptes du Mac", "Apple and Other Mac Accounts"), symbol: "person.crop.circle")
            if source.appleContainerIDs == nil {
                Toggle(t("Inclure uniquement iCloud", "Include iCloud Only"),
                       isOn: Binding(get: { source.appleAccountOnly ?? false }, set: { source.appleAccountOnly = $0 }))
                helper(source.appleAccountOnly == true
                       ? t("Détection automatique du compte iCloud. Si son nom est personnalisé, choisissez-le explicitement ci-dessous.",
                           "Automatically detects the iCloud account. If it has a custom name, choose it explicitly below.")
                       : t("Tous les comptes autorisés sont inclus. Vous pouvez choisir des comptes précis ci-dessous.",
                           "All authorized accounts are included. You can choose specific accounts below."))
            } else {
                HStack {
                    Text(t("\(source.appleContainerIDs?.count ?? 0) compte(s) sélectionné(s)",
                           "\(source.appleContainerIDs?.count ?? 0) Account(s) Selected"))
                        .font(.callout)
                    Spacer()
                    Button(t("Détection automatique", "Automatic Detection")) { source.appleContainerIDs = nil }
                        .buttonStyle(.link)
                }
                helper(t("La sélection explicite des comptes est prioritaire sur le filtre iCloud.",
                         "Explicit account selection takes priority over the iCloud filter."))
            }
            HStack {
                Button(loadedAppleAccounts ? t("Actualiser les comptes…", "Refresh Accounts…") : t("Choisir le compte…", "Choose Account…"), action: loadAppleAccounts)
                    .disabled(loadingAppleAccounts)
                    .accessibilityIdentifier("chooseAppleAccount")
                if loadingAppleAccounts { ProgressView().controlSize(.small) }
            }
            if loadedAppleAccounts {
                if appleAccounts.isEmpty {
                    helper(t("Aucun compte accessible. Vérifiez les comptes et autorisations dans Réglages Système.",
                             "No accounts are accessible. Check accounts and permissions in System Settings."))
                } else {
                    ForEach(appleAccounts) { account in
                        Toggle(account.name, isOn: Binding(get: {
                            source.appleContainerIDs?.contains(account.id) == true
                        }, set: { selected in
                            var ids = Set(source.appleContainerIDs ?? [])
                            if selected { ids.insert(account.id) } else { ids.remove(account.id) }
                            source.appleContainerIDs = ids.sorted()
                        }))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            if source.appleContainerIDs?.isEmpty == true {
                Text(t("Sélectionnez au moins un compte ou rétablissez la détection automatique.",
                       "Select at Least One Account or Restore Automatic Detection."))
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func loadAppleAccounts() {
        let kind = source.kind
        loadingAppleAccounts = true
        Task {
            defer { loadingAppleAccounts = false }
            do {
                let accounts = try await SauviloLocale.$french.withValue(model.isFrench) {
                    switch kind {
                    case .contacts: return try await AppleSources.availableContactAccounts()
                    case .calendars: return try await AppleSources.availableCalendarAccounts()
                    case .reminders: return try await RemindersSources.availableAccounts()
                    case .notes: return try await NotesSources.availableAccounts()
                    case .mail: return try await MailSources.availableAccounts()
                    default: return []
                    }
                }
                guard source.kind == kind else { return }
                appleAccounts = accounts
                loadedAppleAccounts = true
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private var photoFields: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            SillageHeading(title: t("Photothèque", "Photo Library"), symbol: "photo")
            Toggle(t("Inclure les photos", "Include photos"), isOn: $source.includeImages)
            Toggle(t("Inclure les vidéos", "Include videos"), isOn: $source.includeVideos)
            Toggle(t("Inclure les versions retouchées et données d’ajustement",
                     "Include Rendered Edits and Adjustment Data"), isOn: $source.includeEdits)
            helper(t("La restauration actuelle récupère les fichiers dans un dossier. La réapplication des retouches modifiables dans Photos devra être validée lors de l’ajout de cette fonction.",
                     "Current restoration recovers files into a folder. Reapplying editable adjustments in Photos will be validated when that feature is added."))
            Toggle(t("Inclure les médias des albums partagés", "Include Media from Shared Albums"), isOn: $source.includeShared)
            Toggle(t("Inclure les éléments masqués", "Include hidden items"), isOn: $source.includeHidden)
            TextField(t("Albums à inclure", "Albums to Include"), text: separated($source.albumFilter))
            helper(t("Séparez les noms d’albums par des virgules. Laissez vide pour inclure tous les albums.",
                     "Separate album names with commas. Leave blank to include all albums."))
        }
    }

    private var needsFolder: Bool { source.kind == .folder || source.kind == .icloudDrive || isExport }
    private var isExport: Bool { source.kind == .exportArchive || source.kind == .icloudMail }
    private var supportsExclusions: Bool { needsFolder || isCloud }
    private var isCloud: Bool { [.googleDrive, .gmail, .amazonS3].contains(source.kind) }
    private var cloudKind: CloudProviders.Kind { source.kind == .amazonS3 ? .amazonS3 : .googleDrive }

    private var isValid: Bool {
        if needsFolder && source.path.isEmpty { return false }
        if isCloud && !fields.isComplete(for: cloudKind) { return false }
        if source.kind == .photos && !source.includeImages && !source.includeVideos { return false }
        if [.contacts, .calendars, .reminders, .notes, .mail].contains(source.kind), source.enabled, source.appleContainerIDs?.isEmpty == true { return false }
        if source.kind == .safariBookmarks && source.path.isEmpty { return false }
        return true
    }

    private func validate() {
        let configuration = fields.configuration(for: cloudKind)
        validated = false
        validating = true
        Task {
            defer { validating = false }
            do {
                let pending = try fields.pendingCredentials(for: configuration)
                if source.kind == .gmail {
                    try await CloudProviders.validateGmail(configuration, credentials: pending ?? CloudProviders.loadCredentials(for: configuration))
                } else if let pending {
                    try await CloudProviders.validate(configuration, credentials: pending)
                } else {
                    try await CloudProviders.validate(configuration)
                }
                validated = true
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        var candidate = source
        candidate.albumFilter.removeAll(where: \.isEmpty)
        candidate.exclusions.removeAll(where: \.isEmpty)
        candidate.name = fallbackName(source.name, fallback: sourceKind(source.kind, french: model.isFrench))
        if isCloud {
            let configuration = fields.configuration(for: cloudKind)
            do {
                if let credentials = try fields.pendingCredentials(for: configuration) {
                    try CloudProviders.saveCredentials(credentials, for: configuration)
                }
                candidate.cloud = configuration
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        if let index = model.sources.firstIndex(where: { $0.id == candidate.id }) {
            model.sources[index] = candidate
        } else {
            model.sources.append(candidate)
        }
        dismiss()
    }
}

private enum SillageDestinationType: String, CaseIterable {
    case folder, googleDrive, amazonS3

    func title(_ french: Bool) -> String {
        switch self {
        case .folder: french ? "Dossier ou volume du Finder" : "Finder Folder or Volume"
        case .googleDrive: "Google Drive"
        case .amazonS3: "Amazon S3"
        }
    }

    var cloud: CloudProviders.Kind? {
        switch self {
        case .folder: nil
        case .googleDrive: .googleDrive
        case .amazonS3: .amazonS3
        }
    }
}

@MainActor
private struct SillageDestinationEditor: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let existing: BackupDestination?
    @State private var destination: BackupDestination
    @State private var type: SillageDestinationType
    @State private var fields: SillageCloudFields
    @State private var password = ""
    @State private var passwordConfirmation = ""
    @State private var override = false
    @State private var plan: BackupPlan
    @State private var error: String?
    @State private var validating = false
    @State private var validated = false

    init(model: AppModel, existing: BackupDestination?) {
        self.model = model
        self.existing = existing
        _destination = State(initialValue: existing ?? BackupDestination(name: ""))
        let kind = existing?.cloud?.kind
        _type = State(initialValue: kind == .amazonS3 ? .amazonS3 : (kind == .googleDrive ? .googleDrive : .folder))
        _fields = State(initialValue: SillageCloudFields(configuration: existing?.cloud))
        _override = State(initialValue: existing?.planOverride != nil)
        _plan = State(initialValue: existing?.planOverride ?? model.plan)
    }

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? t("Ajouter une destination", "Add Destination") :
                    t("Modifier la destination", "Edit Destination"))
                .font(.title2.weight(.semibold))
            ScrollView {
                fieldsView.padding(.trailing, 3)
            }
            .scrollClipDisabled()
            .frame(maxHeight: 490)
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                Spacer()
                Button(t("Annuler", "Cancel"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(t("Enregistrer", "Save"), action: save).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid || validating)
            }
        }
        .padding(22)
        .frame(width: 570)
        .onChange(of: type) { _, newType in
            if newType != .folder && destination.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                destination.name = newType.title(model.isFrench)
            }
            validated = false
            error = nil
        }
        .onChange(of: fields) { _, _ in validated = false }
    }

    private var fieldsView: some View {
        VStack(alignment: .leading, spacing: 13) {
            Picker(t("Type de destination", "Destination type"), selection: $type) {
                ForEach(SillageDestinationType.allCases, id: \.self) { item in
                    Text(item.title(model.isFrench)).tag(item)
                }
            }
            .disabled(existing != nil)
            TextField(t("Nom", "Name"), text: $destination.name)
            Toggle(t("Utiliser cette destination", "Use this destination"), isOn: $destination.enabled)
            if let kind = type.cloud {
                SillageCloudEditor(model: model, kind: kind, forWriting: true, fields: $fields)
                HStack {
                    Button(t("Tester la connexion", "Test Connection")) { validate(kind) }
                        .disabled(!fields.isComplete(for: kind) || validating)
                    if validating { ProgressView().controlSize(.small) }
                    if validated {
                        SillageStatus(title: t("Connexion vérifiée", "Connected"),
                                      symbol: "checkmark.circle", tone: .green)
                    }
                }
            } else {
                HStack {
                    Text(destination.path.isEmpty ? t("Aucun dossier sélectionné", "No folder selected") : destination.path)
                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        .help(destination.path)
                    Spacer()
                    Button(t("Choisir un dossier…", "Choose Folder…")) {
                        if let url = selectFileDirectory(title: t("Destination de sauvegarde", "Backup Destination"),
                                                         prompt: t("Choisir", "Choose"), canCreate: true) {
                            destination.path = url.path
                            if destination.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                destination.name = url.lastPathComponent
                            }
                        }
                    }
                }
                helper(t("Dossier local, disque externe, NAS ou espace cloud accessible dans le Finder.",
                         "A local folder, external disk, NAS, or cloud space available in Finder."))
            }
            Divider()
            Toggle(t("Chiffrer les nouvelles archives", "Encrypt New Archives"), isOn: $destination.encrypted)
            if destination.encrypted {
                helper(t("Conservez ce mot de passe pour restaurer vos archives sur un autre Mac.",
                         "Keep this password to restore your archives on another Mac."))
                if existing?.encrypted != true {
                    SecureField(t("Mot de passe", "Password"), text: $password)
                    SecureField(t("Confirmer le mot de passe", "Confirm password"), text: $passwordConfirmation)
                }
            }
            Divider()
            Toggle(t("Planification propre à cette destination", "Schedule This Destination Separately"), isOn: $override)
            if override { SillagePlanFields(plan: $plan, french: model.isFrench) }
        }
    }

    private var isValid: Bool {
        if let kind = type.cloud {
            if !fields.isComplete(for: kind) { return false }
        } else if destination.path.isEmpty {
            return false
        }
        if destination.encrypted {
            if existing?.encrypted != true && password.isEmpty { return false }
            if password != passwordConfirmation { return false }
        }
        return true
    }

    private func validate(_ kind: CloudProviders.Kind) {
        let configuration = fields.configuration(for: kind)
        validated = false
        validating = true
        Task {
            defer { validating = false }
            do {
                let credentials = try fields.pendingCredentials(for: configuration)
                    ?? CloudProviders.loadCredentials(for: configuration)
                try await CloudProviders.validate(configuration, credentials: credentials, forWriting: true)
                validated = true
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func save() {
        var candidate = destination
        candidate.name = fallbackName(destination.name, fallback: type.title(model.isFrench))
        candidate.planOverride = override ? plan : nil
        do {
            if let kind = type.cloud {
                let configuration = fields.configuration(for: kind)
                if let credentials = try fields.pendingCredentials(for: configuration) {
                    try CloudProviders.saveCredentials(credentials, for: configuration)
                }
                candidate.cloud = configuration
            }
            if candidate.encrypted && !password.isEmpty {
                try model.setPassword(password, for: candidate)
            }
        } catch {
            self.error = error.localizedDescription
            return
        }
        if let index = model.destinations.firstIndex(where: { $0.id == candidate.id }) {
            model.destinations[index] = candidate
        } else {
            model.destinations.append(candidate)
        }
        dismiss()
    }
}

private func helper(_ text: String) -> some View {
    Text(text).font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
}

private func separated(_ list: Binding<[String]>) -> Binding<String> {
    Binding {
        list.wrappedValue.joined(separator: ", ")
    } set: { text in
        list.wrappedValue = text.components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

private func fallbackName(_ name: String, fallback: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? fallback : trimmed
}

private struct SillageCloudFields: Equatable {
    var location: String
    var region: String
    var prefix: String
    var endpoint: String
    var pathStyle: Bool
    var credentialID: String
    let alreadyConfigured: Bool
    var accessKey = ""
    var secretKey = ""
    var sessionToken = ""
    var accessToken = ""
    var refreshToken = ""
    var clientID = ""
    var clientSecret = ""

    init(configuration: CloudProviders.Configuration?) {
        location = configuration?.location ?? ""
        region = configuration?.region ?? "eu-west-3"
        prefix = configuration?.prefix ?? ""
        endpoint = configuration?.endpoint ?? ""
        pathStyle = configuration?.pathStyle ?? true
        credentialID = configuration?.credentialID ?? UUID().uuidString
        alreadyConfigured = configuration != nil
    }

    func isComplete(for kind: CloudProviders.Kind) -> Bool {
        switch kind {
        case .amazonS3:
            let hasKeys = !accessKey.isEmpty && !secretKey.isEmpty
            return !location.trimmingCharacters(in: .whitespaces).isEmpty &&
                !region.trimmingCharacters(in: .whitespaces).isEmpty && (alreadyConfigured || hasKeys)
        case .googleDrive:
            return alreadyConfigured || !accessToken.isEmpty || (!clientID.isEmpty && !refreshToken.isEmpty)
        }
    }

    func configuration(for kind: CloudProviders.Kind) -> CloudProviders.Configuration {
        let location = location.trimmingCharacters(in: .whitespacesAndNewlines)
        var configuration = CloudProviders.Configuration(kind: kind,
            location: location.isEmpty && kind == .googleDrive ? "root" : location,
            region: region.trimmingCharacters(in: .whitespacesAndNewlines),
            prefix: prefix.trimmingCharacters(in: .whitespacesAndNewlines), credentialID: credentialID)
        let address = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.endpoint = kind == .amazonS3 && !address.isEmpty ? address : nil
        configuration.pathStyle = kind == .amazonS3 && !address.isEmpty ? pathStyle : nil
        return configuration
    }

    func pendingCredentials(for configuration: CloudProviders.Configuration) throws -> CloudProviders.Credentials? {
        let fields = [accessKey, secretKey, sessionToken, accessToken, refreshToken, clientID, clientSecret]
        guard fields.contains(where: { !$0.isEmpty }) else { return nil }
        let stored = alreadyConfigured ? try CloudProviders.loadCredentials(for: configuration) : .init()
        switch configuration.kind {
        case .amazonS3:
            let updatingKeys = !accessKey.isEmpty || !secretKey.isEmpty
            return .init(accessKey: accessKey.isEmpty ? stored.accessKey : accessKey,
                         secretKey: secretKey.isEmpty ? stored.secretKey : secretKey,
                         sessionToken: sessionToken.isEmpty && !updatingKeys ? stored.sessionToken : sessionToken)
        case .googleDrive:
            return .init(accessToken: accessToken.isEmpty ? stored.accessToken : accessToken,
                         refreshToken: refreshToken.isEmpty ? stored.refreshToken : refreshToken,
                         clientID: clientID.isEmpty ? stored.clientID : clientID,
                         clientSecret: clientSecret.isEmpty ? stored.clientSecret : clientSecret)
        }
    }
}

@MainActor
private struct SillageCloudEditor: View {
    @ObservedObject var model: AppModel
    let kind: CloudProviders.Kind
    let forWriting: Bool
    var forGmail = false
    @Binding var fields: SillageCloudFields
    @State private var authorizing = false
    @State private var authorizationError: String?

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Divider()
            if kind == .amazonS3 {
                TextField(t("Nom du compartiment S3", "S3 bucket name"), text: $fields.location)
                TextField(t("Région de signature", "Signing Region"), text: $fields.region)
                TextField(t("Endpoint compatible S3 (facultatif)", "S3-Compatible Endpoint (Optional)"), text: $fields.endpoint)
                    .help(t("Adresse HTTPS du fournisseur. Laissez vide pour Amazon S3.",
                            "Provider HTTPS address. Leave blank for Amazon S3."))
                if !fields.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Toggle(t("Placer le compartiment dans le chemin", "Put Bucket in URL Path"), isOn: $fields.pathStyle)
                }
                TextField(t("Préfixe d’objets (facultatif)", "Object prefix (optional)"), text: $fields.prefix)
                SecureField(t("Identifiant de clé d’accès", "Access key ID"), text: $fields.accessKey)
                SecureField(t("Clé d’accès secrète", "Secret access key"), text: $fields.secretKey)
                SecureField(t("Jeton de session (facultatif)", "Session token (optional)"), text: $fields.sessionToken)
            } else {
                if forGmail {
                    helper(t("Activez l’API Gmail dans votre projet Google Cloud et créez un client OAuth de type Application de bureau. Google vous demandera d’autoriser la lecture des messages.",
                             "Enable the Gmail API in your Google Cloud project and create a Desktop app OAuth client. Google will ask you to authorize access to read messages."))
                    Link(t("Ouvrir l’API Gmail dans Google Cloud", "Open Gmail API in Google Cloud"),
                         destination: URL(string: "https://console.cloud.google.com/apis/library/gmail.googleapis.com")!)
                } else {
                    TextField(t("Identifiant du dossier Google Drive", "Google Drive folder ID"), text: $fields.location)
                    TextField(t("Sous-dossier (facultatif)", "Subfolder (optional)"), text: $fields.prefix)
                    helper(t("Laissez le dossier vide pour utiliser la racine de Google Drive.",
                             "Leave the folder blank to use the root of Google Drive."))
                }
                TextField(t("Identifiant du client OAuth pour ordinateur", "Desktop OAuth client ID"),
                          text: $fields.clientID)
                SecureField(t("Secret du client OAuth (si requis)", "OAuth client secret (if required)"),
                            text: $fields.clientSecret)
                HStack {
                    Button(forGmail ? t("Autoriser Gmail…", "Authorize Gmail…") :
                           t("Se connecter à Google…", "Connect to Google…"), action: authorize)
                        .disabled(authorizing || fields.clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if authorizing { ProgressView().controlSize(.small) }
                    if !fields.refreshToken.isEmpty {
                        SillageStatus(title: t("Autorisation obtenue", "Authorized"),
                                      symbol: "checkmark.circle", tone: .green)
                    }
                }
                if let authorizationError {
                    Text(authorizationError).foregroundStyle(.red).font(.caption).textSelection(.enabled)
                }
                DisclosureGroup(t("Saisir des jetons existants", "Enter Existing Tokens")) {
                    VStack(alignment: .leading, spacing: 8) {
                        SecureField(t("Jeton d’accès OAuth 2.0", "OAuth 2.0 access token"), text: $fields.accessToken)
                        SecureField(t("Jeton d’actualisation", "Refresh token"), text: $fields.refreshToken)
                    }.padding(.top, 8)
                }
            }
            if fields.alreadyConfigured {
                helper(t("Laissez les informations d’accès vides pour conserver celles du Trousseau.",
                         "Leave the credentials blank to keep the existing Keychain entry."))
            }
        }
    }

    private func authorize() {
        authorizing = true
        authorizationError = nil
        let clientID = fields.clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let clientSecret = fields.clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { authorizing = false }
            do {
                let credentials: CloudProviders.Credentials
                if forGmail {
                    credentials = try await CloudProviders.authorizeGmail(clientID: clientID, clientSecret: clientSecret)
                } else {
                    credentials = try await CloudProviders.authorizeGoogle(clientID: clientID, clientSecret: clientSecret,
                                                                           writeAccess: forWriting)
                }
                fields.accessToken = credentials.accessToken
                fields.refreshToken = credentials.refreshToken
            } catch {
                authorizationError = error.localizedDescription
            }
        }
    }
}

@MainActor
private struct SillageBackupPreviewSheet: View {
    @ObservedObject var model: AppModel
    let destinations: [DestinationBackupPreview]
    var close: () -> Void
    @State private var selectedID: UUID?
    @State private var approvedMissing: Set<UUID> = []

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }

    private var selectedDestination: DestinationBackupPreview? {
        destinations.first { $0.id == selectedID } ?? destinations.first
    }

    private var pendingApprovals: Int {
        destinations.filter { $0.preview.requiresRemovalConfirmation && !approvedMissing.contains($0.id) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(t("Avant la sauvegarde", "Before Backing Up"), systemImage: "list.bullet.clipboard")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(t("Vérifiez les changements par destination. Seules les sources configurées et accessibles sont analysées.",
                   "Review changes for each destination. Only configured, accessible sources are scanned."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let destination = selectedDestination {
                HStack(alignment: .top, spacing: 14) {
                    if destinations.count > 1 { destinationList }
                    ScrollView {
                        SillageDestinationReview(model: model, destination: destination, approvesMissing: Binding(
                            get: { approvedMissing.contains(destination.id) },
                            set: { value in
                                if value { approvedMissing.insert(destination.id) }
                                else { approvedMissing.remove(destination.id) }
                            }
                        ))
                        .id(destination.id)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(height: 384)
            }
            Divider()
            HStack(spacing: 10) {
                if pendingApprovals == 1 {
                    Text(t("1 destination à confirmer", "1 Destination Needs Approval"))
                        .font(.callout).foregroundStyle(.secondary)
                } else if pendingApprovals > 1 {
                    Text(t("\(pendingApprovals) destinations à confirmer", "\(pendingApprovals) Destinations Need Approval"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button(t("Annuler", "Cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
                Button(destinations.count > 1
                       ? t("Sauvegarder sur \(destinations.count) destinations", "Back Up to \(destinations.count) Destinations")
                       : t("Lancer la sauvegarde", "Start Backup")) {
                    close()
                    model.start(reviewed: destinations, approvedMissing: approvedMissing)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(destinations.isEmpty || destinations.contains { $0.preview.sources.isEmpty } ||
                          pendingApprovals > 0 || model.operation != nil)
                .accessibilityIdentifier("confirmBackupPreview")
            }
        }
        .padding(22)
        .frame(width: 684)
    }

    private var destinationList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Destinations", "Destinations"))
                .font(.callout.weight(.semibold)).accessibilityAddTraits(.isHeader)
            List(destinations, selection: Binding(get: { selectedDestination?.id }, set: { selectedID = $0 })) { destination in
                VStack(alignment: .leading, spacing: 3) {
                    Text(destination.destinationName).font(.callout.weight(.medium))
                        .lineLimit(1).help(destination.destinationName)
                    if destination.preview.requiresRemovalConfirmation {
                        Text(approvedMissing.contains(destination.id)
                             ? t("Absences confirmées", "Missing Items Approved") : t("À confirmer", "Needs Approval"))
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        let missing = destination.preview.sources.reduce(0) { $0 + $1.missing }
                        Text(missing == 0 ? t("Aucune absence", "No Missing Items")
                             : t("Éléments absents : \(missing)", "Missing Items: \(missing)"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
                .tag(destination.id)
            }
            .listStyle(.sidebar)
            .accessibilityIdentifier("backupPreviewDestinations")
        }
        .frame(width: 174)
    }
}

@MainActor
private struct SillageDestinationReview: View {
    private enum PreviewFilter: Hashable { case changes, missing, all }

    @ObservedObject var model: AppModel
    let destination: DestinationBackupPreview
    @Binding var approvesMissing: Bool
    @State private var filter: PreviewFilter?
    @State private var query = ""

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }
    private var locale: Locale { Locale(identifier: model.isFrench ? "fr" : "en") }
    private var preview: BackupPreview { destination.preview }
    private var activeFilter: PreviewFilter { filter ?? (preview.requiresRemovalConfirmation ? .missing : .changes) }

    private var changes: [PreviewChange] {
        preview.changes.filter { item in
            let matchesFilter: Bool
            switch activeFilter {
            case .changes: matchesFilter = item.kind != .unchanged
            case .missing: matchesFilter = item.kind == .removed
            case .all: matchesFilter = true
            }
            return matchesFilter && (query.isEmpty || item.path.localizedStandardContains(query) ||
                                     item.sourceName.localizedStandardContains(query))
        }
    }

    private var sourceIssues: [String] {
        preview.sources.flatMap { source in source.issues.map { "\(source.sourceName) · \($0)" } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label(destination.destinationName, systemImage: "externaldrive")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 14) {
                previewCount(.added, title: t("Nouveaux", "New"))
                previewCount(.modified, title: t("Modifiés", "Changed"))
                previewCount(.removed, title: t("Absents", "Missing"))
                Spacer()
                VStack(alignment: .trailing, spacing: 3) {
                    Text(preview.totalBytes.formatted(.byteCount(style: .file).locale(locale)))
                        .font(.headline.monospacedDigit())
                    Text(t("Volume connu", "Known Size")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.sources.contains(where: { source in
                source.kind == .photos && preview.sources.contains(where: { $0.sourceID == source.id })
            }) {
                Text(t("La taille des originaux Photos sera connue lors du téléchargement. Elle est exclue de ce total.",
                       "Photos original sizes become available when downloaded and are excluded from this total."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if preview.requiresRemovalConfirmation {
                Label(t("De nombreux éléments sont absents pour cette destination.", "Many Items Are Missing for This Destination."),
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium))
                Toggle(t("Je confirme les absences présentées pour cette destination.",
                         "I Confirm the Missing Items Shown for This Destination."), isOn: $approvesMissing)
                    .accessibilityIdentifier("approveMissingItems")
            }
            ScrollView {
                VStack(spacing: 6) {
                ForEach(preview.sources) { source in
                    HStack {
                        Text(source.sourceName).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(source.issues.isEmpty
                             ? t("\(source.available) en source · \(source.saved) en copie",
                                 "\(source.available) at Source · \(source.saved) in Backup")
                             : t("Non analysée", "Not Scanned"))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                }
            }
            .frame(maxHeight: min(92, CGFloat(preview.sources.count) * 26))
            HStack {
                TextField(t("Rechercher dans la prévisualisation", "Search the Preview"), text: $query)
                    .textFieldStyle(.roundedBorder)
                Picker(t("Afficher", "Show"), selection: Binding(get: { activeFilter }, set: { filter = $0 })) {
                    Text(t("Changements", "Changes")).tag(PreviewFilter.changes)
                    Text(t("Absences", "Missing Items")).tag(PreviewFilter.missing)
                    Text(t("Tous les éléments", "All Items")).tag(PreviewFilter.all)
                }
                .fixedSize()
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(changes) { item in
                        HStack(spacing: 10) {
                            Image(systemName: changeSymbol(item.kind))
                                .foregroundStyle(item.kind == .removed ? Color.orange : Color.accentColor)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.path).lineLimit(1).truncationMode(.middle).help(item.path)
                                Text(item.sourceName).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(changeTitle(item.kind)).font(.caption).foregroundStyle(.secondary)
                            if item.size > 0 {
                                Text(item.size.formatted(.byteCount(style: .file).locale(locale)))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                        .padding(.vertical, 6)
                        Divider()
                    }
                    if changes.isEmpty {
                        Text(t("Aucun élément correspondant.", "No Matching Items."))
                            .foregroundStyle(.secondary).padding(.vertical, 12)
                    }
                }
            }
            .frame(height: 142)
            .accessibilityIdentifier("backupPreviewChanges")
            if !sourceIssues.isEmpty {
                DisclosureGroup(t("\(sourceIssues.count) points à vérifier", "\(sourceIssues.count) Items to Review")) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(sourceIssues.enumerated()), id: \.offset) { _, issue in
                                Text(issue).font(.caption).textSelection(.enabled)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 100)
                }
            }
        }
    }

    private func previewCount(_ kind: ChangeKind, title: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(preview.changes.filter { $0.kind == kind }.count.formatted(.number.locale(locale)))
                .font(.title2.weight(.semibold).monospacedDigit())
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func changeSymbol(_ kind: ChangeKind) -> String {
        switch kind {
        case .added: "plus.circle"
        case .modified: "arrow.triangle.2.circlepath"
        case .removed: "archivebox"
        case .unchanged: "checkmark.circle"
        }
    }

    private func changeTitle(_ kind: ChangeKind) -> String {
        switch kind {
        case .added: t("Nouveau", "New")
        case .modified: t("Modifié", "Changed")
        case .removed: t("Absent", "Missing")
        case .unchanged: t("Inchangé", "Unchanged")
        }
    }
}

@MainActor
private struct SillageRestoreReportSheet: View {
    @ObservedObject var model: AppModel
    let report: RestoreReport

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }
    private var locale: Locale { Locale(identifier: model.isFrench ? "fr" : "en") }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(t("Rapport de restauration", "Restore Report"),
                  systemImage: report.issues.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.title2.weight(.semibold))
                .foregroundStyle(report.issues.isEmpty ? Color.primary : .orange)
            LabeledContent(t("Éléments rétablis", "Items Restored"),
                           value: "\(report.restored.formatted()) / \(report.requested.formatted())")
            LabeledContent(t("Volume rétabli", "Data Restored"),
                           value: report.bytes.formatted(.byteCount(style: .file).locale(locale)))
            Text(report.folderURL.path)
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .lineLimit(2).truncationMode(.middle).help(report.folderURL.path)
            if !report.issues.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                            Text(issue).font(.callout).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 200)
            }
            HStack {
                Button(t("Ouvrir le dossier", "Open Folder")) { NSWorkspace.shared.open(report.folderURL) }
                Spacer()
                Button(t("Fermer", "Close")) { model.dismissRestoreReport() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 530)
        .accessibilityIdentifier("restoreReport")
    }
}
