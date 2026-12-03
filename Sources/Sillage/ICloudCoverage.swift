import SwiftUI

/// Describes the data paths this release actually implements, independently of
/// the switches that enable iCloud synchronization in System Settings.
enum ICloudCoverageCategory: String, CaseIterable, Identifiable {
    case photos, drive, contacts, calendars
    case mail, notes, safari, shortcuts, freeform, pages, numbers, keynote, voiceMemos, passwords
    case reminders, messages, home, stocks, maps, wallet, siri, faceTime, findMy

    var id: String { rawValue }

    enum Status: Equatable {
        case native, authorizedFile, documents, manual, planned, local, unsupported

        func title(french: Bool) -> String {
            switch self {
            case .native: french ? "Connecteur natif" : "Native Connector"
            case .authorizedFile: french ? "Fichier autorisé" : "Authorized File"
            case .documents: french ? "Documents à autoriser" : "Authorize Documents"
            case .manual: french ? "Export manuel" : "Manual Export"
            case .planned: french ? "À intégrer" : "Not Implemented Yet"
            case .local: french ? "Archive locale partielle à préparer" : "Prepare a Partial Local Archive"
            case .unsupported: french ? "Non pris en charge nativement" : "No Native Support"
            }
        }
    }

    var status: Status {
        switch self {
        case .photos, .drive, .contacts, .calendars, .reminders, .notes, .mail: .native
        case .safari: .authorizedFile
        case .pages, .numbers, .keynote: .documents
        case .shortcuts, .freeform, .voiceMemos, .passwords, .wallet, .faceTime: .manual
        case .messages: .local
        case .home, .stocks, .maps, .siri, .findMy: .unsupported
        }
    }

    var nativeKind: SourceKind? {
        switch self {
        case .photos: .photos
        case .drive: .icloudDrive
        case .contacts: .contacts
        case .calendars: .calendars
        case .reminders: .reminders
        case .notes: .notes
        case .mail: .mail
        case .safari: .safariBookmarks
        default: nil
        }
    }

    var hasGuide: Bool { ![.photos, .drive, .contacts, .calendars, .reminders].contains(self) }

    func title(french: Bool) -> String {
        switch self {
        case .photos: "Photos iCloud"
        case .drive: "iCloud Drive"
        case .contacts: french ? "Contacts iCloud" : "iCloud Contacts"
        case .calendars: french ? "Calendriers iCloud" : "iCloud Calendars"
        case .mail: "iCloud Mail"
        case .notes: "Notes"
        case .safari: "Safari"
        case .shortcuts: french ? "Raccourcis" : "Shortcuts"
        case .freeform: "Freeform"
        case .pages: "Pages"
        case .numbers: "Numbers"
        case .keynote: "Keynote"
        case .voiceMemos: french ? "Dictaphone" : "Voice Memos"
        case .passwords: french ? "Mots de passe et Trousseau" : "Passwords and Keychain"
        case .reminders: french ? "Rappels" : "Reminders"
        case .messages: "Messages"
        case .home: french ? "Maison" : "Home"
        case .stocks: french ? "Bourse" : "Stocks"
        case .maps: french ? "Plans" : "Maps"
        case .wallet: french ? "Cartes (Wallet)" : "Wallet"
        case .siri: "Siri"
        case .faceTime: "FaceTime"
        case .findMy: french ? "Localiser" : "Find My"
        }
    }

    var symbol: String {
        switch self {
        case .photos: "photo.on.rectangle"
        case .drive: "icloud"
        case .contacts: "person.crop.rectangle"
        case .calendars: "calendar"
        case .mail: "envelope"
        case .notes: "note.text"
        case .safari: "safari"
        case .shortcuts: "square.stack.3d.up"
        case .freeform: "scribble.variable"
        case .pages: "doc.text"
        case .numbers: "tablecells"
        case .keynote: "play.rectangle"
        case .voiceMemos: "waveform"
        case .passwords: "key"
        case .reminders: "checklist"
        case .messages: "message"
        case .home: "house"
        case .stocks: "chart.line.uptrend.xyaxis"
        case .maps: "map"
        case .wallet: "wallet.pass"
        case .siri: "sparkles"
        case .faceTime: "video"
        case .findMy: "location.circle"
        }
    }

    func detail(french: Bool) -> String {
        switch self {
        case .photos:
            french ? "Ressources et métadonnées exposées par Photos après autorisation. Les éléments réellement accessibles sont analysés avant copie."
                : "Resources and metadata exposed by Photos after authorization. Accessible items are inspected before copying."
        case .drive:
            french ? "Fichiers du dossier iCloud Drive sélectionné et autorisé. Les données privées de toutes les apps ne sont pas incluses automatiquement."
                : "Files in the selected, authorized iCloud Drive folder. Every app’s private data is not automatically included."
        case .contacts:
            french ? "Export vCard des comptes autorisés. Choisissez explicitement le compte si son nom iCloud est personnalisé."
                : "vCard export from authorized accounts. Choose the account explicitly if its iCloud name is customized."
        case .calendars:
            french ? "Export ICS des comptes autorisés, avec lecture de Calendrier. Le rapport précise les données et pièces jointes non exposées."
                : "ICS export from authorized accounts using Calendar access. The report identifies unavailable fields and attachments."
        case .mail:
            french ? "Lecture des comptes choisis dans Mail, messages accessibles et pièces jointes téléchargées. Les éléments indisponibles sont signalés. L’assistant .mbox reste disponible."
                : "Reads selected Mail accounts, accessible messages and downloaded attachments. Unavailable items are reported. The .mbox export guide remains available."
        case .notes:
            french ? "Lecture des comptes autorisés dans Notes, notes accessibles et pièces jointes exposées. Les notes verrouillées et autres limites sont signalées. Un assistant PDF/Markdown est aussi proposé."
                : "Reads authorized Notes accounts, accessible notes and exposed attachments. Locked notes and other limitations are reported. A PDF/Markdown export guide is also available."
        case .safari:
            french ? "Autorisez Bookmarks.plist pour produire des signets HTML/JSON. Pour d’autres données, l’assistant guide l’export Safari ZIP ; sa source exige une destination chiffrée."
                : "Authorize Bookmarks.plist to produce HTML/JSON bookmarks. For other data, the guide walks through Safari ZIP export; that source requires an encrypted destination."
        case .shortcuts:
            french ? "Exportez les raccourcis en fichiers .shortcut, puis ajoutez-les. Les liens iCloud seuls ne remplacent pas les fichiers."
                : "Export shortcuts as .shortcut files, then add them. iCloud links alone do not replace the files."
        case .freeform:
            french ? "Assistant d’export PDF des tableaux ou scènes. Ce rendu ne recrée pas un tableau éditable ; un lien de copie peut expirer."
                : "Guided PDF export of boards or scenes. This rendering does not recreate an editable board; a copy link can expire."
        case .pages, .numbers, .keynote:
            french ? "Autorisez les dossiers contenant les documents. Ils sont copiés comme fichiers ; aucun historique de collaboration n’est garanti. Ne les ajoutez pas deux fois s’ils sont déjà couverts."
                : "Authorize the folders containing documents. Files are copied without a guarantee of collaboration history. Avoid adding files already covered by another source."
        case .voiceMemos:
            french ? "Exportez ou faites glisser les enregistrements vers un dossier, puis ajoutez ces fichiers audio."
                : "Export or drag recordings into a folder, then add those audio files."
        case .passwords:
            french ? "Assistant d’export CSV manuel après authentification dans Mots de passe. Le Trousseau complet n’est pas exporté. La source exige une destination chiffrée."
                : "Guided manual CSV export after authentication in Passwords. The entire Keychain is not exported. The source requires an encrypted destination."
        case .reminders:
            french ? "Export des listes et champs de rappels exposés par EventKit : échéances, état, notes et récurrences accessibles. Le rapport précise les fonctions et pièces jointes non exposées."
                : "Exports reminder lists and fields exposed by EventKit, including available due dates, completion state, notes and recurrence. The report identifies unavailable features and attachments."
        case .messages:
            french ? "Assistant pour imprimer les conversations choisies en PDF et enregistrer leurs pièces jointes. Il produit une archive de lecture partielle, sans réinjecter une base Messages ni garantir tout iCloud."
                : "Guides you through printing selected conversations to PDF and saving attachments. This creates a partial reading archive without reinserting a Messages database or guaranteeing all iCloud content."
        case .home:
            french ? "Aucune sauvegarde native Maison dans cette version. Les réglages de synchronisation iCloud n’activent pas une archive Maison dans Sauvilo."
                : "No native Home backup in this version. iCloud synchronization settings do not enable a Home archive in Sauvilo."
        case .stocks:
            french ? "Aucun connecteur des listes Bourse dans cette version. Leur synchronisation entre appareils ne constitue pas une copie dans Sauvilo."
                : "No Stocks watchlist connector in this version. Synchronizing between devices does not create a copy in Sauvilo."
        case .maps:
            french ? "Aucun connecteur de bibliothèque Plans. Le partage d’un lieu ou d’un guide ne garantit pas une archive complète des lieux, notes et historiques."
                : "No Maps library connector. Sharing a place or guide does not guarantee a complete archive of places, notes and history."
        case .wallet:
            french ? "Assistant pour les titres .pkpass que l’émetteur permet de partager. Les cartes de paiement, Apple Pay et l’ensemble de Wallet ne sont pas exportés."
                : "Guides you through eligible .pkpass passes that their issuer allows you to share. Payment cards, Apple Pay and the entire Wallet are not exported."
        case .siri:
            french ? "Aucun connecteur des réglages, de la personnalisation ou de l’historique Siri dans cette version."
                : "No Siri settings, personalization or history connector in this version."
        case .faceTime:
            french ? "Aucun connecteur d’historique FaceTime. Des messages vidéo peuvent être enregistrés manuellement depuis iPhone/iPad, puis ajoutés comme fichiers ou via Photos."
                : "No FaceTime history connector. Video messages can be saved manually from iPhone/iPad, then added as files or through Photos."
        case .findMy:
            french ? "Aucune archive native des appareils, objets, personnes et positions Localiser dans cette version."
                : "No native archive of Find My devices, items, people or locations in this version."
        }
    }

    var helpURL: URL {
        let address: String
        switch self {
        case .photos, .drive, .contacts, .calendars, .mail, .voiceMemos, .faceTime:
            address = "https://support.apple.com/108306"
        case .notes: address = "https://support.apple.com/guide/notes/not201900c07/mac"
        case .safari: address = "https://support.apple.com/guide/safari/ibrwebf10132/mac"
        case .shortcuts: address = "https://support.apple.com/guide/shortcuts-mac/apdf01f8c054/mac"
        case .freeform: address = "https://support.apple.com/guide/freeform/frfm201900c07/mac"
        case .pages: address = "https://support.apple.com/guide/icloud/mm98fd90cafd/icloud"
        case .numbers: address = "https://support.apple.com/guide/icloud/mmf0255ec86f/icloud"
        case .keynote: address = "https://support.apple.com/guide/icloud/mmcdd3425536/icloud"
        case .passwords: address = "https://support.apple.com/guide/passwords/mchl35b12625/mac"
        case .reminders: address = "https://developer.apple.com/documentation/eventkit/ekreminder"
        case .messages: address = "https://support.apple.com/guide/messages/welcome/mac"
        case .home: address = "https://developer.apple.com/documentation/homekit/hmhomemanager"
        case .stocks: address = "https://support.apple.com/guide/stocks/st60e8b8ef98/mac"
        case .maps: address = "https://support.apple.com/guide/maps/mpsa4871840a/mac"
        case .wallet: address = "https://support.apple.com/111112"
        case .siri: address = "https://www.apple.com/legal/privacy/data/en/ask-siri-dictation/"
        case .findMy: address = "https://developer.apple.com/find-my/"
        }
        return URL(string: address)!
    }
}

@MainActor
struct SauviloICloudCoverage: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var onConfigure: () -> Void
    var onConfigureSource: (SourceKind) -> Void
    var onGuide: (ICloudCoverageCategory) -> Void
    @State private var search = ""

    private func t(_ french: String, _ english: String) -> String { model.t(french, english) }
    private var categories: [ICloudCoverageCategory] {
        ICloudCoverageCategory.allCases.filter {
            search.isEmpty || $0.title(french: model.isFrench).localizedStandardContains(search)
                || $0.status.title(french: model.isFrench).localizedStandardContains(search)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Label(t("Couverture iCloud", "iCloud Coverage"), systemImage: "icloud")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text(t("Les interrupteurs iCloud de macOS règlent la synchronisation. Les copies créées par Sauvilo dépendent des connecteurs, des dossiers autorisés et des exports ajoutés.",
                   "macOS iCloud switches control synchronization. Copies created by Sauvilo depend on connectors, authorized folders and added exports."))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(t("\(sauviloICloudKinds.count) catégories natives iCloud accessibles, plus les signets Safari sur fichier autorisé. Les assistants préparent les autres exports avec leurs limites et leur date.",
                   "\(sauviloICloudKinds.count) accessible native iCloud categories, plus Safari bookmarks from an authorized file. Guides prepare other exports with their limitations and date."))
                .font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            TextField(t("Rechercher une catégorie ou un mode d’accès", "Search a Category or Access Method"), text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("iCloudCoverageSearch")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(categories) { category in
                        coverageRow(category)
                        Divider().padding(.vertical, 9)
                    }
                    if categories.isEmpty {
                        Text(t("Aucune catégorie correspondante.", "No Matching Category."))
                            .foregroundStyle(.secondary).padding(.vertical, 20)
                    }
                }.padding(.trailing, 3)
            }
            .frame(height: 350)
            .accessibilityIdentifier("iCloudCoverageCategories")
            HStack(spacing: 10) {
                Button(t("Configurer les \(sauviloICloudKinds.count) catégories…", "Configure the \(sauviloICloudKinds.count) Categories…"), action: onConfigure)
                Menu(t("Assistant d’export…", "Export Guide…")) {
                    ForEach(ICloudCoverageCategory.allCases.filter(\.hasGuide)) { category in
                        Button(category.title(french: model.isFrench)) { onGuide(category) }
                    }
                }
                .accessibilityIdentifier("iCloudCoverageAddExport")
                Spacer()
                Button(t("Fermer", "Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .controlSize(.regular)
        }
        .padding(24)
        .frame(width: 740)
        .accessibilityIdentifier("iCloudCoverage")
    }

    private func coverageRow(_ category: ICloudCoverageCategory) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: category.symbol)
                .font(.system(size: 16)).foregroundStyle(Color.accentColor)
                .frame(width: 22, height: 21)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(category.title(french: model.isFrench)).font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    Text(category.status.title(french: model.isFrench))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(category.status == .native ? Color.accentColor : Color.secondary)
                }
                Text(category.detail(french: model.isFrench))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if category == .drive {
                    ForEach(model.sources.filter { $0.kind == .icloudDrive && $0.enabled && !$0.path.isEmpty }) { source in
                        Text(t("Dossier configuré : \(source.path)", "Configured Folder: \(source.path)"))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(2).truncationMode(.middle).help(source.path)
                    }
                }
                HStack(spacing: 14) {
                    Link(t("Aide Apple", "Apple Help"), destination: category.helpURL)
                    if let nativeKind = category.nativeKind {
                        Button(t("Configurer…", "Configure…")) { onConfigureSource(nativeKind) }
                            .buttonStyle(.link)
                    }
                    if category.hasGuide {
                        Button(t("Ouvrir l’assistant…", "Open Guide…")) { onGuide(category) }
                            .buttonStyle(.link)
                            .accessibilityIdentifier("guide-\(category.rawValue)")
                    }
                }
                .font(.caption)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("iCloudCoverage-\(category.rawValue)")
    }
}
