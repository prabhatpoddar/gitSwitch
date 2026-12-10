import SwiftUI

/// Native macOS Settings window for managing profiles, default account, and environment diagnostics.
struct SettingsView: View {
    let store: ProfileStore

    var body: some View {
        TabView {
            ProfilesSettingsTab(store: store)
                .tabItem {
                    Label("Profiles", systemImage: "person.2")
                }

            GeneralSettingsTab(store: store)
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
        }
        .frame(width: 640, height: 470)
        .task {
            await store.refreshSystemState()
        }
    }
}

private struct ProfilesSettingsTab: View {
    let store: ProfileStore

    @State private var selectedProfileID: UUID?
    @State private var editorMode: ProfileEditorView.Mode?

    private var selectedProfile: GitProfile? {
        guard let selectedProfileID else { return nil }
        return store.profiles.first { $0.id == selectedProfileID }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            detailPane
        }
        .onAppear {
            if selectedProfileID == nil {
                selectedProfileID = store.activeProfile?.id ?? store.profiles.first?.id
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            List(selection: $selectedProfileID) {
                if store.profiles.isEmpty {
                    Text("No profiles")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.profiles) { profile in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(store.activeProfile?.id == profile.id ? Color.green : Color.clear)
                                .frame(width: 7, height: 7)

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 4) {
                                    Text(profile.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    if store.defaultProfileID == profile.id {
                                        Image(systemName: "star.fill")
                                            .font(.caption2)
                                            .foregroundStyle(.yellow)
                                    }
                                }
                                Text("\(profile.provider.displayName) · \(profile.accountUsername)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .tag(profile.id)
                    }
                }
            }
            .listStyle(.sidebar)
            .onChange(of: selectedProfileID) { _, newValue in
                if newValue != nil, case .create = editorMode {
                    editorMode = nil
                } else if newValue != nil, case .edit = editorMode {
                    editorMode = nil
                }
            }

            Divider()

            HStack(spacing: 4) {
                Menu {
                    Button("Sign in with GitHub in Browser…") {
                        selectedProfileID = nil
                        editorMode = .create(presetName: nil, provider: .github, autoStartBrowserLogin: true)
                    }
                    Button("Sign in with GitLab in Browser…") {
                        selectedProfileID = nil
                        editorMode = .create(presetName: nil, provider: .gitlab, autoStartBrowserLogin: true)
                    }
                    Divider()
                    Button("GitHub Profile") {
                        selectedProfileID = nil
                        editorMode = .create(presetName: nil, provider: .github)
                    }
                    Button("GitLab Profile") {
                        selectedProfileID = nil
                        editorMode = .create(presetName: nil, provider: .gitlab)
                    }
                    Button("Bitbucket Profile") {
                        selectedProfileID = nil
                        editorMode = .create(presetName: nil, provider: .bitbucket)
                    }
                    Divider()
                    Button("Personal Account") {
                        selectedProfileID = nil
                        editorMode = .create(presetName: "Personal")
                    }
                    Button("Company Account") {
                        selectedProfileID = nil
                        editorMode = .create(presetName: "Company")
                    }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28, height: 22)
                .help("Add a new profile")

                Button {
                    if let selectedProfile {
                        store.deleteProfile(selectedProfile)
                        selectedProfileID = store.profiles.first?.id
                        editorMode = nil
                    }
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .disabled(selectedProfile == nil)
                .help("Delete selected profile")

                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: 210)
    }

    @ViewBuilder
    private var detailPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                activeAccountSummaryCard

                if let editorMode {
                    ProfileEditorView(
                        store: store,
                        mode: editorMode,
                        compact: false,
                        onCancel: {
                            self.editorMode = nil
                        },
                        onSaved: { saved in
                            self.editorMode = nil
                            self.selectedProfileID = saved.id
                        }
                    )
                    .padding(14)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                } else if let profile = selectedProfile {
                    profileDetailCard(profile)
                } else {
                    emptyDetailState
                }
            }
            .padding(18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var activeAccountSummaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Active Account")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let active = store.activeProfile {
                    Label(active.name, systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Text("Not matched to a profile")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Git Identity")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if let name = store.systemState.gitUserName,
                       let email = store.systemState.gitUserEmail {
                        Text("\(name) <\(email)>")
                            .font(.caption)
                    } else {
                        Text("Unset")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                HStack(spacing: 16) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("GitHub CLI (gh)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(store.systemState.ghActiveUser ?? (store.systemState.isGHAvailable ? "Not signed in" : "Not installed"))
                            .font(.caption)
                            .foregroundStyle(store.systemState.ghActiveUser == nil ? .orange : .primary)
                    }

                    VStack(alignment: .trailing, spacing: 2) {
                        Text("GitLab CLI (glab)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(store.systemState.glabActiveUser ?? (store.systemState.isGLabAvailable ? "Not signed in" : "Not installed"))
                            .font(.caption)
                            .foregroundStyle(store.systemState.glabActiveUser == nil ? .secondary : .primary)
                    }
                }
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func profileDetailCard(_ profile: GitProfile) -> some View {
        let isActive = store.activeProfile?.id == profile.id
        let isDefault = store.defaultProfileID == profile.id
        let hasToken = store.hasKeychainToken(for: profile.id)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(profile.name)
                            .font(.title3.weight(.semibold))
                        if isActive {
                            Text("Active")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(.green)
                        }
                        if isDefault {
                            Text("Default")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.16), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("Updated \(profile.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Edit") {
                    editorMode = .edit(profile)
                }
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Provider")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(profile.provider.displayName) (\(profile.host))")
                        .font(.body)
                        .textSelection(.enabled)
                }
                GridRow {
                    Text("Git Username")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(profile.gitUsername)
                        .font(.body)
                        .textSelection(.enabled)
                }
                GridRow {
                    Text("Git Email")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(profile.gitEmail)
                        .font(.body)
                        .textSelection(.enabled)
                }
                GridRow {
                    Text(profile.provider.usernameFieldLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(profile.accountUsername)
                        .font(.body)
                        .textSelection(.enabled)
                }
                GridRow {
                    Text("Keychain Token")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if hasToken {
                        Label("Stored securely in macOS Keychain", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text(noTokenDescription(for: profile.provider))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    Task { await store.switchToProfile(profile) }
                } label: {
                    if store.switchingProfileID == profile.id {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(isActive ? "Re-verify & Switch" : "Switch to Profile")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.switchingProfileID != nil)

                Button(isDefault ? "Clear Default" : "Set as Default") {
                    store.defaultProfileID = isDefault ? nil : profile.id
                }

                Spacer()

                Button("Delete", role: .destructive) {
                    store.deleteProfile(profile)
                    selectedProfileID = store.profiles.first?.id
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func noTokenDescription(for provider: GitProvider) -> String {
        switch provider {
        case .github:
            return "None stored (uses gh keyring)"
        case .gitlab:
            return "None stored (uses glab CLI)"
        case .bitbucket:
            return "None stored (uses SSH or existing Git credential)"
        }
    }

    private var emptyDetailState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Create Your Account Profiles")
                .font(.headline)
            Text("Sign in with GitHub or GitLab in your browser, or configure a GitHub, GitLab, or Bitbucket profile manually.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                Button {
                    editorMode = .create(presetName: "Personal", provider: .github, autoStartBrowserLogin: true)
                } label: {
                    Label("Sign in with GitHub", systemImage: "globe")
                }
                .buttonStyle(.borderedProminent)

                Button("Add GitLab") {
                    editorMode = .create(presetName: nil, provider: .gitlab)
                }

                Button("Add Bitbucket") {
                    editorMode = .create(presetName: nil, provider: .bitbucket)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct GeneralSettingsTab: View {
    @Bindable var store: ProfileStore

    var body: some View {
        Form {
            Section("Default Profile") {
                Picker("Default Account", selection: $store.defaultProfileID) {
                    Text("None").tag(Optional<UUID>.none)
                    ForEach(store.profiles) { profile in
                        Text("\(profile.name) (\(profile.provider.displayName): \(profile.accountUsername))")
                            .tag(Optional(profile.id))
                    }
                }

                Toggle("Switch to default profile when GitSwitcher launches", isOn: $store.applyDefaultOnLaunch)
                    .disabled(store.defaultProfileID == nil)
            }

            Section("Notifications") {
                Toggle("Show macOS notifications on profile switch", isOn: $store.notificationsEnabled)
            }

            Section("Environment") {
                LabeledContent("Git Executable") {
                    Text(store.systemState.gitPath ?? "Not found")
                        .font(.caption)
                        .foregroundStyle(store.systemState.isGitAvailable ? Color.primary : Color.red)
                }

                if let gitVersion = store.systemState.gitVersion {
                    LabeledContent("Git Version") {
                        Text(gitVersion)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("GitHub CLI (gh)") {
                    Text(store.systemState.ghPath ?? "Not found (install with: brew install gh)")
                        .font(.caption)
                        .foregroundStyle(store.systemState.isGHAvailable ? Color.primary : Color.orange)
                }

                if let ghVersion = store.systemState.ghVersion {
                    LabeledContent("gh Version") {
                        Text(ghVersion)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Authenticated gh Accounts") {
                    if store.systemState.ghAuthenticatedUsers.isEmpty {
                        Text("None detected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(store.systemState.ghAuthenticatedUsers.joined(separator: ", "))
                            .font(.caption)
                    }
                }

                LabeledContent("Git HTTPS Credential (github.com)") {
                    if let credUser = store.systemState.gitCredentialUser {
                        Text(credUser)
                            .font(.caption)
                            .foregroundStyle(store.systemState.isGitCredentialMismatched ? Color.orange : Color.green)
                    } else {
                        Text("Not resolved")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("GitLab CLI (glab)") {
                    Text(store.systemState.glabPath ?? "Not found (install with: brew install glab)")
                        .font(.caption)
                        .foregroundStyle(store.systemState.isGLabAvailable ? Color.primary : Color.secondary)
                }

                if let glabVersion = store.systemState.glabVersion {
                    LabeledContent("glab Version") {
                        Text(glabVersion)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Authenticated glab Accounts") {
                    if store.systemState.glabAuthenticatedUsers.isEmpty {
                        Text("None detected")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(store.systemState.glabAuthenticatedUsers.joined(separator: ", "))
                            .font(.caption)
                    }
                }

                LabeledContent("Git HTTPS Credential (gitlab.com)") {
                    if let credUser = store.systemState.gitCredentialUser(forHost: GitProvider.gitlab.defaultHost) {
                        Text(credUser)
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text("Not resolved")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Git HTTPS Credential (bitbucket.org)") {
                    if let credUser = store.systemState.gitCredentialUser(forHost: GitProvider.bitbucket.defaultHost) {
                        Text(credUser)
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text("Not resolved")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Button("Re-check Environment") {
                    Task { await store.refreshSystemState() }
                }
            }

            Section("Security") {
                Text("Profile names, Git identities, and provider usernames (GitHub, GitLab, Bitbucket) are stored locally in Application Support. Optional tokens and app passwords are stored exclusively in the macOS Keychain—never in plain text. GitSwitcher never overwrites ~/.ssh or deletes existing CLI credentials.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
