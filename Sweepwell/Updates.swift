import SwiftUI
import AppKit
import Sparkle
import SweepwellKit

/// Updates with Sparkle. Once a day Sweepwell downloads the list of releases (appcast.xml) from
/// its latest GitHub release and sends nothing about the Mac or what it found. A new version is
/// downloaded in the background and installed when Sweepwell quits, replacing the old copy, and
/// only if it carries a valid signature from Sweepwell's signing key (SUPublicEDKey) and passes
/// Sparkle's code-signature check.
@MainActor
@Observable
final class Updates: NSObject, SPUStandardUserDriverDelegate {
    static let shared = Updates()

    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    /// Check for Updates… is possible now (not while a check is running).
    var canCheck = false

    private override init() {
        super.init()
        let info = Bundle.main.infoDictionary ?? [:]
        let environment = ProcessInfo.processInfo.environment
        // Debug builds, UI checks in a demo home and tests never update themselves: their build
        // number is not a release's, so every check would offer to replace them.
        #if DEBUG
        let debug = true
        #else
        let debug = false
        #endif
        guard !debug, info["SUFeedURL"] != nil, (info["SUPublicEDKey"] as? String)?.isEmpty == false,
              !ScanEnvironmentFlags.isFixture, environment["XCTestConfigurationFilePath"] == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: self)
        self.controller = controller
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            DispatchQueue.main.async { self?.canCheck = can }
        }
    }

    var isAvailable: Bool { controller != nil }

    func checkForUpdates() {
        // Sweepwell often runs as a menu bar app with no Dock icon; bring it forward so the
        // update window is not left behind other apps.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    var automaticallyDownloads: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    var lastCheck: Date? { controller?.updater.lastUpdateCheckDate }

    // MARK: SPUStandardUserDriverDelegate

    /// A scheduled check that finds an update (with automatic installs turned off) shows
    /// Sparkle's window. In menu bar mode Sweepwell has no Dock icon, so become a regular app
    /// for it; closing the window drops back to the menu bar like any other Sweepwell window.
    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard handleShowingUpdate else { return }
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.regular)
            NSApp.activate()
        }
    }
}

/// Sweepwell › Check for Updates…
struct UpdateCommands: Commands {
    let updates: Updates

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { updates.checkForUpdates() }
                .disabled(!updates.canCheck)
        }
    }
}

/// Settings › Updates.
struct UpdateSettingsSection: View {
    let updates: Updates
    @State private var automatic = false
    @State private var download = false
    @State private var last: Date?

    var body: some View {
        Section {
            if updates.isAvailable {
                Toggle("Check for updates automatically", isOn: $automatic)
                    .onChange(of: automatic) { _, value in updates.automaticallyChecks = value }
                Toggle("Download and install updates automatically", isOn: $download)
                    .onChange(of: download) { _, value in updates.automaticallyDownloads = value }
                    .disabled(!automatic)
                HStack {
                    Text(last.map { "Last checked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Not checked yet")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Now") { updates.checkForUpdates(); refreshSoon() }
                        .disabled(!updates.canCheck)
                }
            } else {
                Text("This copy of Sweepwell was built without update checks. New versions are on GitHub.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("A check downloads the list of Sweepwell releases from GitHub about once a day and sends nothing about this Mac or your files. A new version installs when you quit Sweepwell, and only if it carries Sweepwell's signature.")
                .font(.caption).foregroundStyle(.secondary)
        } header: {
            Text("Updates")
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        automatic = updates.automaticallyChecks
        download = updates.automaticallyDownloads
        last = updates.lastCheck
    }

    private func refreshSoon() { DispatchQueue.main.asyncAfter(deadline: .now() + 3) { refresh() } }
}
