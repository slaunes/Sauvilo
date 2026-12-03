import SwiftUI

@main
struct SauviloApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Sauvilo", id: "dashboard") {
            Dashboard(model: model)
                .environment(\.locale, Locale(identifier: model.isFrench ? "fr" : "en"))
                .frame(minWidth: 750, minHeight: 580)
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandMenu(model.t("Navigateur", "Browser")) {
                Button(model.t("Parcourir les sauvegardes", "Browse Backups")) {
                    model.requestBrowser()
                    showDashboard()
                }
                .keyboardShortcut("b", modifiers: [.command, .option])
            }
            CommandMenu(model.t("Sauvegarde", "Backup")) {
                Button(model.t("Sauvegarder maintenant", "Back Up Now")) {
                    showDashboard()
                    model.requestStart()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
                .disabled(model.operation != nil)
            }
        }

        MenuBarExtra("Sauvilo", systemImage: "externaldrive.badge.timemachine") {
            if let active = model.operation {
                Text(active.title)
                if let phase = active.phase { Text(phase.title(french: model.isFrench)) }
                if !active.detail.isEmpty { Text(active.detail) }
                if let fraction = active.fraction {
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))
                        .locale(Locale(identifier: model.isFrench ? "fr" : "en"))))
                    Text("\(active.completed) / \(active.total)")
                }
                if active.canPause {
                    Button(active.paused ? model.t("Reprendre", "Resume") : model.t("Pause", "Pause")) {
                        if active.paused { model.resume() } else { model.pause() }
                    }
                }
                Button(model.t("Arrêter", "Stop")) { model.stop() }
            } else {
                if let last = model.runs.first(where: { $0.isTrash != true }) {
                    Text(model.t("Dernière exécution", "Last Run"))
                    Text(last.started.formatted(date: .abbreviated, time: .shortened))
                }
                Button(model.t("Sauvegarder maintenant", "Back Up Now")) {
                    showDashboard()
                    model.requestStart()
                }
            }
            Divider()
            Button(model.t("Afficher Sauvilo", "Show Sauvilo")) { showDashboard() }
            Button(model.t("Quitter Sauvilo", "Quit Sauvilo")) { NSApplication.shared.terminate(nil) }
                .disabled(model.operation != nil)
        }
    }

    private func showDashboard() {
        openWindow(id: "dashboard")
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}
