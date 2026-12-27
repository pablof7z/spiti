#if targetEnvironment(macCatalyst)
import SwiftUI

struct BrowserSettingsView: View {
    @Bindable var settings: BrowserCookieImportSettings = .shared
    @State private var newDomainText: String = ""
    @State private var availableProfiles: [String] = ["Default"]
    @State private var importingDomain: String?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var trimmedDraftDomain: String? {
        BrowserCookieDomainMatcher.normalizeSiteDomain(newDomainText)
    }

    var body: some View {
        Form {
            Section {
                Picker("Source Browser", selection: $settings.sourceBrowser) {
                    ForEach(ChromiumBrowserKind.allCases) { browser in
                        Text(browser.displayName).tag(browser)
                    }
                }
                .accessibilityIdentifier("browser-cookie-source-picker")

                Picker("Profile", selection: $settings.profileName) {
                    ForEach(profileChoices, id: \.self) { profile in
                        Text(profile).tag(profile)
                    }
                }
                .accessibilityIdentifier("browser-cookie-profile-picker")
            } header: {
                Text("Source")
            } footer: {
                Text("Reading cookies from \(settings.sourceBrowser.displayName) requires approving a one-time macOS Keychain prompt for “\(settings.sourceBrowser.keychainService)” and allowing Spiti+ to read \(settings.sourceBrowser.displayName)’s app data.")
            }

            Section {
                HStack(spacing: 8) {
                    TextField("Add site (e.g. google.com)", text: $newDomainText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(addDraftDomain)
                        .accessibilityIdentifier("browser-cookie-add-domain-field")

                    Button("Add", action: addDraftDomain)
                        .disabled(trimmedDraftDomain == nil)
                        .accessibilityIdentifier("browser-cookie-add-domain-button")
                }

                if settings.autoImportDomains.isEmpty {
                    Text("No sites selected. Add a domain above or enable Auto-Import from any web pane’s actions menu.")
                        .font(.callout)
                        .foregroundStyle(HighContrastTint.secondaryText)
                } else {
                    ForEach(settings.autoImportDomains, id: \.self) { domain in
                        HStack(spacing: 10) {
                            Text(domain)
                                .font(.body)
                            Spacer()
                            if importingDomain == domain {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Button("Import Now") {
                                    importNow(domain: domain)
                                }
                                .buttonStyle(.borderless)
                                .font(.callout)
                                .disabled(importingDomain != nil)
                            }
                            Button(role: .destructive) {
                                settings.removeAutoImportDomain(domain)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(domain)")
                        }
                        .accessibilityIdentifier("browser-cookie-domain-row-\(domain)")
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            settings.removeAutoImportDomain(settings.autoImportDomains[index])
                        }
                    }
                }
            } header: {
                Text("Auto-Import Sites")
            } footer: {
                Text("When you visit a selected site in a Spiti+ web pane, matching cookies are copied from \(settings.sourceBrowser.displayName) before the page loads. Only cookies transfer — localStorage, Cloudflare checks, and rotating tokens that log out \(settings.sourceBrowser.displayName) are not shared.")
            }

            if let statusMessage {
                Section {
                    Label(statusMessage, systemImage: "checkmark.circle")
                        .foregroundStyle(HighContrastTint.secondaryText)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Browser")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            refreshProfiles()
        }
        .onChange(of: settings.sourceBrowser) { _, _ in
            BrowserCookieSyncCoordinator.shared.resetSessionCache()
            refreshProfiles()
        }
        .onChange(of: settings.profileName) { _, _ in
            BrowserCookieSyncCoordinator.shared.resetSessionCache()
        }
        .alert("Cookie Import", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var profileChoices: [String] {
        if availableProfiles.contains(settings.profileName) {
            return availableProfiles
        }
        return [settings.profileName] + availableProfiles
    }

    private func refreshProfiles() {
        let profiles = settings.availableProfiles(for: settings.sourceBrowser)
        availableProfiles = profiles
        if !profiles.contains(settings.profileName), let first = profiles.first {
            settings.profileName = first
        }
    }

    private func addDraftDomain() {
        guard let added = settings.addAutoImportDomain(newDomainText) else { return }
        newDomainText = ""
        statusMessage = "Added \(added) to auto-import sites."
    }

    private func importNow(domain: String) {
        importingDomain = domain
        statusMessage = nil
        Task {
            defer { importingDomain = nil }
            do {
                let result = try await BrowserCookieSyncCoordinator.shared.importCookies(
                    forSiteDomain: domain,
                    force: true
                )
                if result.importedCount == 0 {
                    statusMessage = "No active cookies found for \(domain) in \(result.browser.displayName)."
                } else {
                    let noun = result.importedCount == 1 ? "cookie" : "cookies"
                    statusMessage = "Imported \(result.importedCount) \(noun) for \(domain) from \(result.browser.displayName)."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
#endif
