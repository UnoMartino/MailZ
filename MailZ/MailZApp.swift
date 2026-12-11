import AppKit
import SwiftUI

final class MailZAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = MailZApp.loadAppIcon() {
            NSApp.applicationIconImage = icon
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
struct MailZApp: App {
    @NSApplicationDelegateAdaptor(MailZAppDelegate.self) private var appDelegate
    @State private var appEnvironment = AppEnvironment()

    static func loadAppIcon() -> NSImage? {
        if let img = NSImage(named: "AppIconLogo") {
            return img
        }
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSImage(named: "AppIcon")
    }

    var body: some Scene {
        let language = appEnvironment.settingsStore.data.appLanguage

        WindowGroup {
            MainSplitView()
                .id(appEnvironment.uiReloadToken)
                .environment(appEnvironment)
                .modifier(AppLocaleModifier(language: language))
                .frame(minWidth: 960, minHeight: 620)
                .task {
                    await appEnvironment.bootstrap()
                }
        }
        .defaultSize(width: 1320, height: 820)
        .commands {
            AppCommands(env: appEnvironment)
        }

        WindowGroup("composer.window.title", id: "composer", for: ComposerDraftContext.self) { $context in
            ComposerWindowView(context: context ?? ComposerDraftContext(mode: .newEmail))
                .environment(appEnvironment)
                .modifier(AppLocaleModifier(language: language))
        }
        .defaultSize(width: 800, height: 660)

        WindowGroup("Thread", id: "thread-window", for: ThreadWindowContext.self) { $context in
            Group {
                if let context {
                    ThreadWindowView(context: context)
                        .environment(appEnvironment)
                } else {
                    ContentUnavailableView("No Thread Selected", systemImage: "envelope.open")
                }
            }
            .modifier(AppLocaleModifier(language: language))
        }
        .defaultSize(width: 980, height: 700)

        WindowGroup("Message", id: "message-window", for: MessageWindowContext.self) { $context in
            Group {
                if let context {
                    SingleMessageWindowView(messageId: context.messageId)
                        .environment(appEnvironment)
                } else {
                    ContentUnavailableView("No Message Selected", systemImage: "envelope")
                }
            }
            .modifier(AppLocaleModifier(language: language))
        }
        .defaultSize(width: 760, height: 620)

        WindowGroup("Wydanie / Wysyłka", id: "dispatch-rma", for: DispatchWindowContext.self) { $context in
            DispatchRMAWindowView(context: context ?? DispatchWindowContext())
                .environment(appEnvironment)
                .modifier(AppLocaleModifier(language: language))
        }
        .defaultSize(width: 840, height: 760)

        Settings {
            SettingsView()
                .environment(appEnvironment)
                .modifier(AppLocaleModifier(language: language))
        }
    }
}

private struct AppLocaleModifier: ViewModifier {
    let language: AppLanguage
    @Environment(\.locale) private var systemLocale

    func body(content: Content) -> some View {
        content.environment(\.locale, language.overrideLocale ?? systemLocale)
    }
}
