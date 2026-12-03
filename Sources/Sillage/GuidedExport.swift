import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension ICloudCoverageCategory {
    var followsLiveDocuments: Bool { [.pages, .numbers, .keynote].contains(self) }
    var importsPreparedFiles: Bool {
        followsLiveDocuments || [.mail, .notes, .safari, .shortcuts, .freeform, .voiceMemos, .passwords, .messages, .wallet, .faceTime].contains(self)
    }
    var requiresExportEncryption: Bool { self == .passwords || self == .safari }

    var applicationID: String? {
        switch self {
        case .photos: "com.apple.Photos"
        case .drive: "com.apple.finder"
        case .contacts: "com.apple.AddressBook"
        case .calendars: "com.apple.iCal"
        case .reminders: "com.apple.reminders"
        case .mail: "com.apple.mail"
        case .notes: "com.apple.Notes"
        case .safari: "com.apple.Safari"
        case .shortcuts: "com.apple.shortcuts"
        case .freeform: "com.apple.freeform"
        case .pages: "com.apple.iWork.Pages"
        case .numbers: "com.apple.iWork.Numbers"
        case .keynote: "com.apple.iWork.Keynote"
        case .voiceMemos: "com.apple.VoiceMemos"
        case .passwords: "com.apple.Passwords"
        case .messages: "com.apple.MobileSMS"
        case .home: "com.apple.Home"
        case .stocks: "com.apple.stocks"
        case .maps: "com.apple.Maps"
        case .wallet: nil
        case .siri: "com.apple.Siri"
        case .faceTime: "com.apple.FaceTime"
        case .findMy: "com.apple.findmy"
        }
    }

    var importExtensions: [String] {
        switch self {
        case .mail: ["mbox", "eml"]
        case .notes: ["pdf", "md", "markdown"]
        case .safari: ["zip", "html", "htm"]
        case .shortcuts: ["shortcut"]
        case .freeform: ["pdf"]
        case .voiceMemos: ["m4a", "wav", "aiff", "mp3", "mp4"]
        case .passwords: ["csv"]
        case .messages: ["pdf", "jpg", "jpeg", "png", "heic", "mov", "mp4", "m4a", "txt", "docx", "xlsx"]
        case .wallet: ["pkpass"]
        case .faceTime: ["mov", "mp4", "m4v"]
        default: []
        }
    }

    func guideSteps(french: Bool) -> [String] {
        switch self {
        case .mail:
            french ? ["Dans Mail, choisissez les boîtes à conserver et attendez le téléchargement des messages et pièces jointes souhaités.",
                      "Choisissez Boîte aux lettres → Exporter la boîte aux lettres et enregistrez les dossiers .mbox dans un dossier dédié. Vous pouvez aussi enregistrer des messages .eml.",
                      "Conservez les dossiers .mbox entiers. Choisissez ci-dessous l’export ou le dossier qui les contient, puis vérifiez son périmètre."]
                : ["In Mail, select the mailboxes to keep and wait for the messages and attachments you need to download.",
                   "Choose Mailbox → Export Mailbox and save the .mbox folders in a dedicated folder. You can also save .eml messages.",
                   "Keep complete .mbox folders. Select the export or its containing folder below, then review its scope."]
        case .notes:
            french ? ["Dans Notes, ouvrez les notes à conserver. Déverrouillez vous-même les notes protégées si vous souhaitez les exporter.",
                      "Choisissez Fichier → Exporter au format PDF, ou l’export Markdown lorsqu’il est proposé par votre version de macOS.",
                      "Enregistrez les exports dans un dossier dédié. Enregistrez séparément les pièces jointes originales nécessaires : le PDF d’une note ne garantit pas leur contenu complet."]
                : ["In Notes, open the notes to keep. Unlock protected notes yourself if you want to export them.",
                   "Choose File → Export as PDF, or Markdown export when offered by your macOS version.",
                   "Save exports in a dedicated folder. Save required original attachments separately: a note’s PDF does not guarantee their complete contents."]
        case .safari:
            french ? ["Dans Safari, choisissez Fichier → Exporter les données de navigation. Sur une version plus ancienne, l’export des signets HTML peut être proposé séparément.",
                      "Choisissez les profils et données voulus. Effectuez vous-même toute authentification demandée par Safari.",
                      "Enregistrez le ZIP ou le HTML dans un emplacement privé, puis sélectionnez-le ici. L’export peut contenir des mots de passe et cartes en clair ; sa source exigera une destination chiffrée."]
                : ["In Safari, choose File → Export Browsing Data to File. Older versions may offer a separate HTML bookmark export.",
                   "Choose the required profiles and data. Complete any authentication requested by Safari yourself.",
                   "Save the ZIP or HTML in a private location, then select it here. Exports can contain plaintext passwords and cards; this source will require an encrypted destination."]
        case .shortcuts:
            french ? ["Dans Raccourcis, sélectionnez les raccourcis à conserver.",
                      "Choisissez Fichier → Exporter, choisissez les options de partage proposées par Apple et enregistrez les fichiers .shortcut.",
                      "Sélectionnez les fichiers obtenus ou leur dossier dédié. Un lien iCloud seul n’est pas un fichier de sauvegarde."]
                : ["In Shortcuts, select the shortcuts to keep.",
                   "Choose File → Export, choose the sharing options offered by Apple, and save the .shortcut files.",
                   "Select those files or their dedicated folder. An iCloud link alone is not a backup file."]
        case .freeform:
            french ? ["Dans Freeform, ouvrez le tableau à conserver.",
                      "Choisissez l’export du tableau ou des scènes en PDF et enregistrez le résultat dans un dossier dédié.",
                      "Sélectionnez ce PDF. Cette méthode conserve un rendu, pas un tableau natif éditable ; renommer un fichier ou garder seulement un lien de copie ne suffit pas."]
                : ["In Freeform, open the board to keep.",
                   "Export the board or scenes as PDF and save the result in a dedicated folder.",
                   "Select that PDF. This method retains a rendering, not an editable native board; renaming a file or keeping only a copy link is insufficient."]
        case .pages, .numbers, .keynote:
            french ? ["Enregistrez vos documents dans \(title(french: french)) avant la sauvegarde.",
                             "Dans le Finder, ouvrez le dossier de documents voulu, notamment celui de \(title(french: french)) dans iCloud Drive. Téléchargez les documents nécessaires si macOS le demande.",
                             "Autorisez ce dossier ci-dessous. Sauvilo suivra ensuite ses fichiers à chaque sauvegarde. Évitez un dossier déjà couvert par une autre source."]
                : ["Save your documents in \(title(french: french)) before backing up.",
                   "In Finder, open the required document folder, including \(title(french: french))’s folder in iCloud Drive. Download the documents if macOS requests it.",
                   "Authorize that folder below. Sauvilo will then track its files on each backup. Avoid a folder already covered by another source."]
        case .voiceMemos:
            french ? ["Dans Dictaphone, choisissez les enregistrements voulus.",
                      "Faites-les glisser vers un dossier du Finder ou utilisez Partager pour obtenir de vrais fichiers audio.",
                      "Sélectionnez les fichiers audio ou leur dossier ci-dessous. Vérifiez que tous les enregistrements souhaités ont été exportés."]
                : ["In Voice Memos, choose the recordings you need.",
                   "Drag them into a Finder folder or use Share to obtain actual audio files.",
                   "Select those audio files or their folder below. Check that every required recording was exported."]
        case .passwords:
            french ? ["Ouvrez Mots de passe et authentifiez-vous vous-même avec la méthode demandée par macOS. Sauvilo ne lit pas vos identifiants pour réaliser l’export.",
                      "Choisissez Fichier → Exporter tous les mots de passe, ou uniquement les mots de passe sélectionnés, puis enregistrez le CSV dans un emplacement privé.",
                      "Sélectionnez le CSV ci-dessous. La source exigera une destination chiffrée. Le fichier d’export original reste en clair à l’endroit où vous l’avez enregistré."]
                : ["Open Passwords and authenticate yourself as macOS requests. Sauvilo does not read your credentials to perform the export.",
                   "Choose File → Export All Passwords to File, or export selected passwords, then save the CSV in a private location.",
                   "Select the CSV below. This source will require an encrypted destination. The original exported file remains plaintext where you saved it."]
        case .messages:
            french ? ["Dans Messages, ouvrez une conversation et affichez les messages à conserver. Seul le contenu effectivement disponible sur le Mac pourra être préparé.",
                      "Choisissez Fichier → Imprimer, puis PDF → Enregistrer au format PDF. Vérifiez le PDF, surtout pour les longues conversations.",
                      "Enregistrez séparément les pièces jointes voulues dans le même dossier dédié, puis sélectionnez le PDF ou ce dossier. Ne choisissez pas la base de cache Messages comme archive restaurable."]
                : ["In Messages, open a conversation and display the messages to keep. Only content actually available on the Mac can be prepared.",
                   "Choose File → Print, then PDF → Save as PDF. Check the PDF, especially for long conversations.",
                   "Save required attachments separately into the same dedicated folder, then select the PDF or folder. Do not choose the Messages cache database as a restorable archive."]
        case .wallet:
            french ? ["Sur iPhone, ouvrez Cartes et choisissez un billet ou titre éligible. Utilisez Partager uniquement si l’émetteur le propose.",
                      "Obtenez un véritable fichier .pkpass depuis ce partage ou le site officiel de l’émetteur, puis transférez-le sur ce Mac.",
                      "Sélectionnez le .pkpass ci-dessous. Si aucun fichier partageable n’est disponible, cette méthode ne peut pas préparer de sauvegarde de cet élément."]
                : ["On iPhone, open Wallet and choose an eligible ticket or pass. Use Share only if its issuer offers it.",
                   "Obtain an actual .pkpass file through that sharing flow or the issuer’s official website, then transfer it to this Mac.",
                   "Select the .pkpass below. If no shareable file is available, this method cannot prepare a backup of that item."]
        case .faceTime:
            french ? ["Sur iPhone ou iPad compatible, ouvrez FaceTime puis le message vidéo à conserver.",
                      "Utilisez Enregistrer pour conserver la vidéo, puis exportez le fichier vers ce Mac ou un dossier accessible.",
                      "Sélectionnez les vidéos enregistrées ci-dessous. L’historique des appels et les autres données FaceTime ne sont pas inclus."]
                : ["On a compatible iPhone or iPad, open FaceTime and the video message to keep.",
                   "Use Save to retain the video, then export its file to this Mac or an accessible folder.",
                   "Select the saved videos below. Call history and other FaceTime data are not included."]
        default:
            french ? ["Cette version ne dispose pas d’un export natif complet et restaurable de cette catégorie.",
                      "Consultez les possibilités proposées par Apple et, si utile, demandez une copie des données disponibles sur le portail Données et confidentialité.",
                      "Vérifiez le contenu réellement fourni par Apple. La demande ne garantit ni toutes les données privées synchronisées ni une restauration complète dans l’app d’origine."]
                : ["This version has no complete native, restorable export of this category.",
                   "Review Apple’s available options and, when useful, request a copy of available data through Data & Privacy.",
                   "Check what Apple actually provides. A request guarantees neither all private synchronized data nor a complete restore into the original app."]
        }
    }

    func restorationLimit(french: Bool) -> String {
        switch self {
        case .pages, .numbers, .keynote:
            french ? "Les fichiers du dossier seront suivis automatiquement. Les droits de partage, l’historique de collaboration et toutes les données privées de l’app ne sont pas garantis."
                : "The folder’s files will be tracked automatically. Sharing permissions, collaboration history and all private app data are not guaranteed."
        case .passwords:
            french ? "Le CSV contient les mots de passe exportables, pas tout le Trousseau, les clés d’accès ou les comptes Se connecter avec Apple. La restauration récupère un fichier ; toute réimportation exige votre intervention dans l’app choisie."
                : "The CSV contains exportable passwords, not the entire Keychain, passkeys or Sign in with Apple accounts. Recovery returns a file; importing it requires your action in the chosen app."
        case .messages:
            french ? "Le résultat est une archive de lecture partielle (PDF et pièces jointes). Sauvilo ne réinjecte pas cette archive dans Messages et ne garantit pas tout l’historique iCloud."
                : "The result is a partial reading archive (PDF and attachments). Sauvilo does not insert it into Messages or guarantee all iCloud history."
        case .freeform:
            french ? "Le PDF conserve un rendu visuel, pas un tableau éditable avec toutes ses interactions et collaborations. Un lien de copie expirant ne remplace pas un fichier conservé."
                : "A PDF preserves a visual rendering, not an editable board with all interactions and collaboration. An expiring copy link does not replace a retained file."
        case .wallet:
            french ? "Seuls les titres .pkpass effectivement partageables sont concernés. Les cartes de paiement, clés, identités et données Apple Pay ne sont pas archivées ; validité et import dépendent de l’émetteur et de Wallet."
                : "Only actual shareable .pkpass passes are covered. Payment cards, keys, IDs and Apple Pay data are not archived; validity and import depend on the issuer and Wallet."
        case .safari:
            french ? "Seules les données choisies dans l’export sont copiées. Les sessions, cookies et toutes les données iCloud Safari ne sont pas garantis. La restauration récupère l’archive à importer manuellement."
                : "Only data selected in the export is copied. Sessions, cookies and all iCloud Safari data are not guaranteed. Recovery returns the archive for manual import."
        case .notes:
            french ? "Les PDF et Markdown sont des copies des notes choisies. Vérifiez les pièces jointes, notes verrouillées, liens, tags et collaborations ; la restauration récupère les fichiers préparés."
                : "PDF and Markdown files are copies of selected notes. Check attachments, locked notes, links, tags and collaboration; recovery returns the prepared files."
        case .faceTime:
            french ? "Seuls les fichiers vidéo sélectionnés seront conservés, sans restauration de l’historique FaceTime."
                : "Only selected video files are retained, without restoring FaceTime history."
        default:
            importsPreparedFiles
                ? (french ? "Sauvilo conservera les fichiers préparés et leur date d’export. Il faudra refaire l’export dans l’app d’origine pour inclure de nouvelles données. La restauration récupère ces fichiers dans un dossier."
                          : "Sauvilo retains prepared files and their export date. Repeat the export in the original app to include new data. Recovery returns those files to a folder.")
                : detail(french: french)
        }
    }
}

@MainActor
struct SauviloGuidedExport: View {
    enum Step: Int, CaseIterable { case prepare, select, review }
    @ObservedObject var model: AppModel
    let category: ICloudCoverageCategory
    let existingSource: BackupSource?
    var onSave: (BackupSource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .prepare
    @State private var selectedURL: URL?
    @State private var inspection: GuidedExportInspection?
    @State private var name: String
    @State private var exportDate = Date()
    @State private var confirmed = false
    @State private var error: String?
    @State private var validating = false
    @State private var validationTask: Task<Void, Never>?
    @State private var choosing = false
    @State private var selectionPanel: NSOpenPanel?
    @State private var windowReference = GuidedExportWindowReference()

    init(model: AppModel, category: ICloudCoverageCategory, existingSource: BackupSource? = nil,
         onSave: @escaping (BackupSource) -> Void) {
        self.model = model
        self.category = category
        self.existingSource = existingSource
        self.onSave = onSave
        _selectedURL = State(initialValue: existingSource.flatMap { $0.path.isEmpty ? nil : URL(fileURLWithPath: $0.path) })
        _name = State(initialValue: existingSource?.name ?? category.title(french: model.isFrench)
                      + (category.followsLiveDocuments ? model.t(" — documents", " — Documents") : model.t(" — export", " — Export")))
    }

    private func t(_ fr: String, _ en: String) -> String { model.t(fr, en) }
    private var locale: Locale { Locale(identifier: model.isFrench ? "fr" : "en") }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(t("Assistant — ", "Guide — ") + category.title(french: model.isFrench), systemImage: category.symbol)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if category.importsPreparedFiles { stepHeader }
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    if !category.importsPreparedFiles || step == .prepare { preparation }
                    else if step == .select { selection }
                    else { review }
                }
                .padding(.trailing, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 410)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).lineLimit(4).textSelection(.enabled)
            }
            footer
        }
        .padding(24)
        .frame(width: 690)
        .background(GuidedExportWindowReader(reference: windowReference).frame(width: 0, height: 0))
        .onDisappear {
            validationTask?.cancel()
            cancelSelection()
        }
        .onChange(of: exportDate) { _, _ in confirmed = false }
        .accessibilityIdentifier("guidedExport-\(category.rawValue)")
    }

    private var stepHeader: some View {
        HStack(spacing: 10) {
            ForEach(Step.allCases, id: \.rawValue) { item in
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(item.rawValue <= step.rawValue ? Color.accentColor : Color.secondary.opacity(0.2)).frame(height: 3)
                    Text(stepTitle(item)).font(.caption).foregroundStyle(item == step ? Color.primary : .secondary)
                }
            }
        }
        .accessibilityLabel(t("Étape \(step.rawValue + 1) sur 3", "Step \(step.rawValue + 1) of 3"))
    }

    private func stepTitle(_ value: Step) -> String {
        switch value {
        case .prepare: t("1. Préparer dans l’app", "1. Prepare in the App")
        case .select: t("2. Choisir et vérifier", "2. Select and Validate")
        case .review: t("3. Confirmer la source", "3. Confirm the Source")
        }
    }

    private var preparation: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(t("Les opérations dans l’app Apple sont réalisées par vous. Sauvilo ne valide aucune authentification et n’envoie aucun message.",
                   "You perform the steps in the Apple app. Sauvilo does not approve authentication or send messages."))
                .font(.callout).foregroundStyle(.secondary)
            ForEach(Array(category.guideSteps(french: model.isFrench).enumerated()), id: \.offset) { index, text in
                HStack(alignment: .top, spacing: 10) {
                    Text("\(index + 1)").font(.callout.weight(.semibold)).foregroundStyle(Color.accentColor).frame(width: 18)
                    Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                if category.applicationID != nil {
                    Button(t("Ouvrir l’app sur ce Mac", "Open the App on This Mac"), action: openAppleApp)
                        .accessibilityIdentifier("guidedExportOpenApp")
                }
                Link(t("Instructions Apple", "Apple Instructions"), destination: category.helpURL)
            }
            limitNotice
            if !category.importsPreparedFiles { privacyGuide }
        }
    }

    private var privacyGuide: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text(t("Demander une copie à Apple", "Request a Copy from Apple")).font(.headline)
            Text(t("Sur le portail Données et confidentialité, connectez-vous vous-même, choisissez Obtenir une copie de vos données et les catégories proposées, puis téléchargez le résultat lorsqu’Apple le rend disponible. Les catégories et le contenu fournis varient ; ce parcours n’active pas un connecteur ni une restauration complète dans Sauvilo.",
                   "On Data & Privacy, sign in yourself, choose Get a Copy of Your Data and the offered categories, then download the result when Apple makes it available. Available categories and contents vary; this does not enable a connector or complete restore in Sauvilo."))
                .font(.callout).foregroundStyle(.secondary)
            Link(t("Ouvrir Données et confidentialité", "Open Data & Privacy"), destination: URL(string: "https://privacy.apple.com")!)
            Link(t("Comprendre les demandes de données", "About Data Requests"), destination: URL(string: "https://support.apple.com/102283")!)
        }
    }

    private var selection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(category.followsLiveDocuments
                 ? t("Autorisez le dossier de documents à suivre", "Authorize the Document Folder to Track")
                 : t("Choisissez les fichiers que vous avez préparés", "Choose the Files You Prepared"))
                .font(.headline)
            Text(t("Le validateur contrôle le format réel, le contenu non vide et les chemins. Les liens symboliques ne sont pas acceptés. Il ne vérifie pas que toutes les données de votre compte ont été exportées.",
                   "Validation checks the actual format, nonempty content and paths. Symbolic links are rejected. It does not verify that all your account data was exported."))
                .font(.callout).foregroundStyle(.secondary)
            Button(category.followsLiveDocuments ? t("Choisir un dossier…", "Choose a Folder…") : t("Choisir un fichier ou un dossier…", "Choose a File or Folder…"), action: chooseSelection)
                .disabled(validating || choosing)
                .accessibilityIdentifier("guidedExportChoose")
            if let selectedURL {
                Text(selectedURL.path).font(.callout).textSelection(.enabled).lineLimit(3).truncationMode(.middle).help(selectedURL.path)
            }
            if validating { ProgressView(t("Vérification de la sélection…", "Validating Selection…")) }
            if category.requiresExportEncryption {
                Label(t("Cette source exigera une destination chiffrée.", "This Source Will Require an Encrypted Destination."), systemImage: "lock")
                    .font(.callout).foregroundStyle(Color.accentColor)
            }
            limitNotice
        }
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let inspection, let selectedURL {
                TextField(t("Nom de la source", "Source Name"), text: $name)
                    .textFieldStyle(.roundedBorder)
                LabeledContent(t("Catégorie d’origine", "Original Category"), value: category.title(french: model.isFrench))
                LabeledContent(t("Format validé", "Validated Format"), value: inspection.kindDescription)
                LabeledContent(t("Fichiers à suivre", "Files to Track"), value: "\(inspection.fileCount.formatted()) · \(inspection.bytes.formatted(.byteCount(style: .file).locale(locale)))")
                Text(selectedURL.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                if !inspection.previewPaths.isEmpty {
                    DisclosureGroup(t("Éléments qui seront copiés", "Items That Will Be Copied")) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(inspection.previewPaths.enumerated()), id: \.offset) { _, path in
                                Text(path).font(.caption).lineLimit(1).truncationMode(.middle).help(path)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if category.followsLiveDocuments {
                    Label(t("Dossier suivi automatiquement aux prochaines sauvegardes", "Folder Tracked Automatically in Future Backups"), systemImage: "arrow.triangle.2.circlepath")
                        .font(.callout)
                } else {
                    DatePicker(t("Date réelle de l’export", "Actual Export Date"), selection: $exportDate, displayedComponents: [.date, .hourAndMinute])
                        .accessibilityIdentifier("guidedExportDate")
                    Text(t("Date proposée d’après la dernière modification du fichier. Corrigez-la si nécessaire ; changer la date ne recrée pas l’export. Refaites l’export dans l’app pour inclure de nouvelles données.",
                           "The suggested date comes from the file’s last modification. Correct it if needed; changing the date does not recreate the export. Repeat the export in the app to include new data."))
                        .font(.caption).foregroundStyle(.secondary)
                    if exportDate > Date().addingTimeInterval(60) {
                        Text(t("La date de l’export est dans le futur. Vérifiez la date réelle avant de continuer.",
                               "The Export Date Is in the Future. Check the Actual Date Before Continuing."))
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if exportAgeDays >= max(1, model.plan.notifyAfterDays) {
                        Label(t("Cet export date de \(exportAgeDays) jours : vérifiez s’il doit être refait.", "This Export Is \(exportAgeDays) Days Old: Check Whether It Needs Refreshing."), systemImage: "clock.badge.exclamationmark")
                            .font(.callout).foregroundStyle(.orange)
                    }
                }
                ForEach(Array(inspection.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(warning).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                }
                if category.requiresExportEncryption || existingSource?.requiresEncryptedDestination == true {
                    Label(t("Destination chiffrée obligatoire pour cette source", "Encrypted Destination Required for This Source"), systemImage: "lock.fill")
                        .font(.callout).foregroundStyle(Color.accentColor)
                }
                limitNotice
                Toggle(category.followsLiveDocuments
                       ? t("J’ai vérifié le dossier et le périmètre des documents suivis.", "I Checked the Folder and Scope of Tracked Documents.")
                       : t("J’ai vérifié le contenu, la date et les limites de cet export.", "I Checked This Export’s Contents, Date and Limitations."), isOn: $confirmed)
                    .toggleStyle(.checkbox)
                    .accessibilityIdentifier("guidedExportConfirm")
            }
        }
    }

    private var limitNotice: some View {
        Label {
            Text(category.restorationLimit(french: model.isFrench)).font(.callout).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle").foregroundStyle(Color.accentColor)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }

    private var exportAgeDays: Int { max(0, Calendar.current.dateComponents([.day], from: exportDate, to: Date()).day ?? 0) }

    private var footer: some View {
        HStack {
            if step != .prepare && category.importsPreparedFiles {
                Button(t("Précédent", "Back")) { step = Step(rawValue: step.rawValue - 1) ?? .prepare; error = nil }
                    .disabled(validating || choosing)
            }
            Spacer()
            if category.importsPreparedFiles {
                Button(t("Annuler", "Cancel"), role: .cancel) {
                    cancelSelection()
                    dismiss()
                }.keyboardShortcut(.cancelAction)
            }
            if !category.importsPreparedFiles {
                Button(t("Fermer", "Close")) { dismiss() }.keyboardShortcut(.defaultAction)
            } else if step == .prepare {
                Button(t("Continuer", "Continue")) { step = .select }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            } else if step == .select {
                Button(t("Vérifier la sélection", "Validate Selection"), action: validateSelection)
                    .disabled(selectedURL == nil || validating || choosing)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            } else {
                Button(existingSource == nil ? t("Ajouter cette source", "Add This Source") : t("Actualiser cette source", "Refresh This Source"), action: save)
                    .disabled(!confirmed || inspection == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (!category.followsLiveDocuments && exportDate > Date().addingTimeInterval(60)))
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("guidedExportSave")
            }
        }
    }

    private func openAppleApp() {
        guard let id = category.applicationID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else {
            error = t("Cette app n’est pas disponible sur ce Mac. Suivez les étapes sur l’appareil indiqué.",
                      "This App Is Unavailable on This Mac. Follow the Steps on the Indicated Device.")
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func chooseSelection() {
        guard !choosing, selectionPanel == nil, !validating else { return }
        choosing = true
        let panel = NSOpenPanel()
        selectionPanel = panel
        panel.title = t("Choisir les données préparées", "Choose Prepared Data")
        panel.prompt = t("Utiliser cette sélection", "Use This Selection")
        panel.canChooseDirectories = true
        panel.canChooseFiles = !category.followsLiveDocuments
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        if !category.followsLiveDocuments {
            panel.allowedContentTypes = category.importExtensions.compactMap { UTType(filenameExtension: $0) }
        }
        panel.message = category.followsLiveDocuments
            ? t("Choisissez un dossier contenant les documents à suivre, plutôt qu’un cache de l’application.", "Choose a Folder Containing Documents to Track, Rather Than an App Cache.")
            : t("Choisissez un export réel ou un dossier dédié qui le contient. Un nom de fichier seul ne suffit pas : son format sera vérifié.", "Choose an Actual Export or Its Dedicated Folder. A Filename Alone Is Insufficient: Its Format Will Be Checked.")
        if let selectedURL {
            let directory = (try? selectedURL.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            panel.directoryURL = directory ? selectedURL : selectedURL.deletingLastPathComponent()
        }
        let completion: (NSApplication.ModalResponse) -> Void = { response in
            Task { @MainActor in
                completeSelection(panel, response: response)
            }
        }
        if let owner = selectionWindow() {
            panel.beginSheetModal(for: owner, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    private func selectionWindow() -> NSWindow? {
        var owner = windowReference.window ?? NSApp.keyWindow ?? NSApp.mainWindow
        while let sheet = owner?.attachedSheet, sheet !== selectionPanel {
            owner = sheet
        }
        // Use the SwiftUI sheet itself, never attach the next panel to a file picker.
        if owner is NSSavePanel { return owner?.sheetParent }
        return owner
    }

    private func completeSelection(_ panel: NSOpenPanel, response: NSApplication.ModalResponse) {
        guard selectionPanel === panel else { return }
        if response == .OK, let url = panel.url {
            selectedURL = url
            inspection = nil
            confirmed = false
            error = nil
        }
        panel.orderOut(nil)
        selectionPanel = nil
        choosing = false
    }

    private func cancelSelection() {
        guard let panel = selectionPanel else { return }
        selectionPanel = nil
        choosing = false
        if let owner = panel.sheetParent {
            owner.endSheet(panel, returnCode: .cancel)
        } else {
            panel.cancel(nil)
        }
        panel.orderOut(nil)
    }

    private func validateSelection() {
        guard let selectedURL, !validating, !choosing else { return }
        let categoryID = category.rawValue
        let french = model.isFrench
        validating = true
        error = nil
        validationTask = Task {
            defer { validating = false; validationTask = nil }
            let work = Task.detached(priority: .userInitiated) {
                try SauviloLocale.$french.withValue(french) {
                    try GuidedExportValidator.validate(url: selectedURL, category: categoryID)
                }
            }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
                try Task.checkCancellation()
                inspection = result
                exportDate = result.lastModified
                confirmed = false
                step = .review
            } catch is CancellationError {
            } catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard let selectedURL, inspection != nil, confirmed else { return }
        var source = existingSource ?? BackupSource(name: name, kind: category.followsLiveDocuments ? .folder : .exportArchive)
        source.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        source.kind = category.followsLiveDocuments ? .folder : .exportArchive
        source.path = selectedURL.path
        source.exportCategory = category.rawValue
        source.exportedAt = category.followsLiveDocuments ? nil : exportDate
        source.requiresEncryptedDestination = category.requiresExportEncryption || (existingSource?.requiresEncryptedDestination == true)
        onSave(source)
    }
}


@MainActor
private final class GuidedExportWindowReference {
    weak var window: NSWindow?
}

@MainActor
private struct GuidedExportWindowReader: NSViewRepresentable {
    let reference: GuidedExportWindowReference

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.reference = reference
        return view
    }

    func updateNSView(_ view: WindowView, context: Context) {
        view.reference = reference
        reference.window = view.window
    }

    final class WindowView: NSView {
        weak var reference: GuidedExportWindowReference?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reference?.window = window
        }
    }
}
