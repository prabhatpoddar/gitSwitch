import SwiftUI

/// Reusable live browser OAuth status panel shared between the popover and profile editor.
struct BrowserLoginStatusView: View {
    let store: ProfileStore
    let onRetry: () -> Void

    @State private var copiedCodeFeedback: Bool = false

    var body: some View {
        switch store.browserLoginPhase {
        case .idle:
            EmptyView()

        case .starting(let provider):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Starting \(provider.displayName) browser login…")
                        .font(.subheadline.weight(.medium))
                    Text("Requesting browser authorization from \(provider.displayName).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )

        case .waitingForAuthorization(let provider, let code, let verificationURL):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Complete \(provider.displayName) sign-in in your browser")
                        .font(.subheadline.weight(.semibold))
                }

                if let code {
                    HStack(spacing: 8) {
                        Text(code)
                            .font(.system(.title3, design: .monospaced).weight(.bold))
                            .textSelection(.enabled)

                        Spacer()

                        Button(copiedCodeFeedback ? "Copied" : "Copy Code") {
                            store.copyVerificationCode(code)
                            copiedCodeFeedback = true
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )

                    Text("The one-time code is copied to your clipboard. Authorize in your browser—GitSwitcher will finish automatically in the background.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Approve the authorization request in your browser—GitSwitcher will finish automatically once complete.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 8) {
                    Button {
                        store.openVerificationURL(verificationURL)
                    } label: {
                        Label("Open Browser", systemImage: "arrow.up.right.square")
                    }
                    .controlSize(.small)

                    Button("Copy Link") {
                        store.copyVerificationCode(verificationURL.absoluteString)
                    }
                    .controlSize(.small)

                    Spacer()

                    Button("Cancel", role: .cancel) {
                        store.cancelBrowserLogin()
                    }
                    .controlSize(.small)
                }

                Text("Tip: For a second account, paste the link into a Private/Incognito window or another browser profile.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.25), lineWidth: 1)
            )

        case .fetchingProfileDetails(let provider):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("Authorized! Loading \(provider.displayName) username and email…")
                    .font(.subheadline)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .completed(let account):
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
                Text("Signed in as \(account.accountUsername) (\(account.provider.displayName)) and synced.")
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Dismiss") {
                    store.clearFinishedBrowserLoginState()
                }
                .controlSize(.mini)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.28), lineWidth: 1)
            )

        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.caption)
                    Text(message)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        store.clearFinishedBrowserLoginState()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                Button("Try Browser Sign-In Again", action: onRetry)
                    .controlSize(.small)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
            )
        }
    }
}

/// Form used to create or edit a Git profile for GitHub, GitLab, or Bitbucket,
/// supporting browser OAuth sign-in (GitHub & GitLab) as well as manual configuration and macOS Keychain credentials.
struct ProfileEditorView: View {
    enum Mode: Equatable {
        case create(presetName: String?, provider: GitProvider = .github, autoStartBrowserLogin: Bool = false)
        case edit(GitProfile)
    }

    let store: ProfileStore
    let mode: Mode
    let compact: Bool
    let onCancel: () -> Void
    let onSaved: (GitProfile) -> Void

    @State private var name: String = ""
    @State private var provider: GitProvider = .github
    @State private var host: String = GitProvider.github.defaultHost
    @State private var gitUsername: String = ""
    @State private var gitEmail: String = ""
    @State private var accountUsername: String = ""
    @State private var tokenInput: String = ""
    @State private var clearExistingToken: Bool = false
    @State private var setAsDefault: Bool = false
    @State private var errorMessage: String?

    private var existingProfile: GitProfile? {
        if case .edit(let profile) = mode {
            return profile
        }
        return nil
    }

    private var hasStoredKeychainToken: Bool {
        guard let existingProfile else { return false }
        return !clearExistingToken && store.hasKeychainToken(for: existingProfile.id)
    }

    private var isBrowserLoginInProgress: Bool {
        store.isBrowserLoginActive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack {
                Text(existingProfile == nil ? "New Profile" : "Edit Profile")
                    .font(compact ? .headline : .title3.weight(.semibold))

                Spacer()

                if existingProfile == nil && !isBrowserLoginInProgress {
                    HStack(spacing: 6) {
                        Button("Personal") {
                            applyPreset("Personal")
                        }
                        .controlSize(.small)

                        Button("Company") {
                            applyPreset("Company")
                        }
                        .controlSize(.small)
                    }
                }
            }

            if !isBrowserLoginInProgress {
                providerPickerSection
            }

            browserLoginSection

            if !isBrowserLoginInProgress {
                manualFieldsSection
            }

            if let errorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack {
                if let existingProfile, !compact && !isBrowserLoginInProgress {
                    Button("Delete", role: .destructive) {
                        store.deleteProfile(existingProfile)
                        onCancel()
                    }
                }

                Spacer()

                Button(isBrowserLoginInProgress ? "Close" : "Cancel") {
                    // Only explicit Cancel inside BrowserLoginStatusView kills the background login;
                    // closing the editor keeps browser sign-in running cleanly.
                    onCancel()
                }
                .keyboardShortcut(.cancelAction)

                if !isBrowserLoginInProgress {
                    Button("Save") {
                        save()
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .onAppear(perform: handleAppear)
        .onChange(of: mode) { _, _ in
            handleAppear()
        }
        .onChange(of: provider) { oldProvider, newProvider in
            let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmedHost.isEmpty || trimmedHost == oldProvider.defaultHost {
                host = newProvider.defaultHost
            }
            errorMessage = nil
        }
    }

    private var providerPickerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Provider")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Picker("Provider", selection: $provider) {
                ForEach(GitProvider.allCases) { item in
                    Text(item.displayName).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private var browserLoginSection: some View {
        if case .idle = store.browserLoginPhase {
            if provider.supportsBrowserLogin {
                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        startBrowserLogin()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "globe")
                            Text(existingProfile == nil ? provider.browserSignInTitle : "Re-authenticate with Browser")
                                .fontWeight(.medium)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(compact ? .regular : .large)

                    if existingProfile == nil {
                        HStack {
                            VStack { Divider() }
                            Text("or enter details manually")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            VStack { Divider() }
                        }
                        .padding(.top, 2)
                    }
                }
            }
        } else {
            BrowserLoginStatusView(store: store, onRetry: startBrowserLogin)
        }
    }

    private var manualFieldsSection: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 10) {
            labeledField("Profile Name", placeholder: "Personal or Company", text: $name)
            labeledField("Host", placeholder: provider.defaultHost, text: $host)
            labeledField("Git Username (user.name)", placeholder: "Jane Doe", text: $gitUsername)
            labeledField("Git Email (user.email)", placeholder: "jane@example.com", text: $gitEmail)
            labeledField(provider.usernameFieldLabel, placeholder: provider.usernamePlaceholder, text: $accountUsername)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(provider.tokenFieldLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasStoredKeychainToken {
                        HStack(spacing: 4) {
                            Image(systemName: "lock.fill")
                                .font(.caption2)
                            Text("In Keychain")
                                .font(.caption2)
                            Button("Remove") {
                                clearExistingToken = true
                                tokenInput = ""
                            }
                            .buttonStyle(.link)
                            .font(.caption2)
                        }
                        .foregroundStyle(.green)
                    }
                }

                SecureField(
                    hasStoredKeychainToken ? "Credential ready in macOS Keychain" : provider.tokenPlaceholder,
                    text: $tokenInput
                )
                .textFieldStyle(.roundedBorder)

                if let helpText = provider.tokenHelpText {
                    Text(helpText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Toggle("Set as default profile", isOn: $setAsDefault)
                .font(.subheadline)
                .toggleStyle(.checkbox)
        }
    }

    private func labeledField(_ label: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func applyPreset(_ preset: String) {
        name = preset
        errorMessage = nil
    }

    private func handleAppear() {
        store.clearFinishedBrowserLoginState()
        populateInitialValues()
        if case .create(_, let selectedProvider, let autoStart) = mode,
           autoStart,
           selectedProvider.supportsBrowserLogin,
           !store.isBrowserLoginActive {
            startBrowserLogin()
        }
    }

    private func populateInitialValues() {
        errorMessage = nil
        tokenInput = ""
        clearExistingToken = false

        switch mode {
        case .create(let presetName, let presetProvider, _):
            name = presetName ?? ""
            provider = presetProvider
            host = presetProvider.defaultHost
            gitUsername = ""
            gitEmail = ""
            accountUsername = ""
            setAsDefault = store.profiles.isEmpty
        case .edit(let profile):
            name = profile.name
            provider = profile.provider
            host = profile.host
            gitUsername = profile.gitUsername
            gitEmail = profile.gitEmail
            accountUsername = profile.accountUsername
            setAsDefault = (store.defaultProfileID == profile.id)
        }
    }

    private func startBrowserLogin() {
        errorMessage = nil
        let target = BrowserLoginTarget(
            existingProfileID: existingProfile?.id,
            preferredName: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name,
            setAsDefault: setAsDefault,
            provider: provider,
            host: host
        )
        store.beginBrowserLogin(target: target) { savedProfile in
            onSaved(savedProfile)
        }
    }

    private func save() {
        errorMessage = nil

        let targetID = existingProfile?.id ?? UUID()
        let createdDate = existingProfile?.createdAt ?? Date()
        let profile = GitProfile(
            id: targetID,
            name: name,
            provider: provider,
            host: host,
            gitUsername: gitUsername,
            gitEmail: gitEmail,
            accountUsername: accountUsername,
            createdAt: createdDate,
            updatedAt: Date()
        )

        let tokenUpdate: TokenUpdate
        let trimmedToken = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedToken.isEmpty {
            tokenUpdate = .set(trimmedToken)
        } else if clearExistingToken {
            tokenUpdate = .clear
        } else {
            tokenUpdate = .unchanged
        }

        do {
            try store.saveProfile(profile, tokenUpdate: tokenUpdate)
            if setAsDefault {
                store.defaultProfileID = profile.id
            } else if store.defaultProfileID == profile.id {
                store.defaultProfileID = nil
            }
            onSaved(profile)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
