import AppKit
import SwiftUI

/// Compact menu-bar popup shown when clicking the GitSwitcher icon.
struct MenuBarPopoverView: View {
    let store: ProfileStore

    @Environment(\.openSettings) private var openSettings
    @State private var editorMode: ProfileEditorView.Mode?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let mode = editorMode {
                ProfileEditorView(
                    store: store,
                    mode: mode,
                    compact: true,
                    onCancel: {
                        editorMode = nil
                    },
                    onSaved: { _ in
                        editorMode = nil
                    }
                )
            } else {
                mainPopoverContent
            }
        }
        .padding(14)
        .frame(width: 336)
        .task {
            await store.refreshSystemState()
        }
    }

    @ViewBuilder
    private var mainPopoverContent: some View {
        headerView
        if store.browserLoginPhase != .idle {
            BrowserLoginStatusView(store: store) {
                store.beginBrowserLogin()
            }
        }
        activeAccountBanner
        profilesSection
        statusBannerView
        Divider()
        footerView
    }

    private var headerView: some View {
        HStack(spacing: 8) {
            Image(nsImage: MenuBarIcon.makeTemplateImage())
                .renderingMode(.template)
                .foregroundStyle(.primary)

            Text("GitSwitcher")
                .font(.headline)

            Spacer()

            syncPill

            Button {
                Task { await store.refreshSystemState() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .disabled(store.isRefreshing)
            .help("Refresh Git and GitHub CLI status")

            Button {
                openSettingsWindow()
            } label: {
                Image(systemName: "gearshape")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderless)
            .help("Open Settings")
        }
    }

    private var syncPill: some View {
        let (label, color): (String, Color) = {
            if store.activeProfile != nil {
                return ("Synced", .green)
            } else if store.gitMatchedProfile != nil {
                return ("Git Only", .orange)
            } else if store.systemState.gitUserName != nil || store.systemState.ghActiveUser != nil {
                return ("Custom", .secondary)
            } else {
                return ("Unset", .secondary)
            }
        }()

        return HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
        .overlay(
            Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var activeAccountBanner: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("CURRENT ACTIVE IDENTITY")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                Spacer()

                if let active = store.activeProfile {
                    Text(active.name)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "terminal")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)

                if let name = store.systemState.gitUserName,
                   let email = store.systemState.gitUserEmail {
                    Text("\(name) <\(email)>")
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Global Git user.name / user.email not set")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 14)

                if !store.systemState.isGHAvailable {
                    Text("GitHub CLI (gh) not found")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if let ghUser = store.systemState.ghActiveUser {
                    Text("gh active: \(ghUser)")
                        .font(.caption)
                        .lineLimit(1)
                } else {
                    Text("gh: no active account signed in")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            if store.systemState.isGitCredentialMismatched,
               let credUser = store.systemState.gitCredentialUser {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .frame(width: 14)
                    Text("Git HTTPS credential is cached as '\(credUser)'. Click a profile to sync.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var profilesSection: some View {
        if store.profiles.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Text("No account profiles yet")
                    .font(.subheadline.weight(.medium))
                Text("Sign in with GitHub in your browser to auto-fill credentials, or add a profile manually.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    store.beginBrowserLogin()
                } label: {
                    Label("Sign in with GitHub in Browser", systemImage: "globe")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(store.isBrowserLoginActive)

                HStack(spacing: 8) {
                    Button("+ Personal") {
                        editorMode = .create(presetName: "Personal")
                    }
                    .controlSize(.small)

                    Button("+ Company") {
                        editorMode = .create(presetName: "Company")
                    }
                    .controlSize(.small)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("PROFILES")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)

                ScrollView {
                    VStack(spacing: 7) {
                        ForEach(store.profiles) { profile in
                            let isActive = store.activeProfile?.id == profile.id
                            let isGitOnly = !isActive && (store.gitMatchedProfile?.id == profile.id)
                            ProfileCardView(
                                profile: profile,
                                isActive: isActive,
                                isGitOnlyMatched: isGitOnly,
                                isDefault: store.defaultProfileID == profile.id,
                                isSwitching: store.switchingProfileID == profile.id,
                                hasKeychainToken: store.hasKeychainToken(for: profile.id),
                                onSelect: {
                                    Task { await store.switchToProfile(profile) }
                                },
                                onEdit: {
                                    editorMode = .edit(profile)
                                }
                            )
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
    }

    @ViewBuilder
    private var statusBannerView: some View {
        switch store.bannerState {
        case .idle:
            EmptyView()

        case .switching(let profileName):
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Switching to \(profileName)…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

        case .success(let message):
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.caption)
                Text(message)
                    .font(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button {
                    store.dismissBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.28), lineWidth: 1)
            )

        case .error(let title, let detail, let suggestedCommand):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.red)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button {
                        store.dismissBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if let command = suggestedCommand {
                    HStack(spacing: 6) {
                        Text(command)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(command, forType: .string)
                        }
                        .controlSize(.mini)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.28), lineWidth: 1)
            )
        }
    }

    private var footerView: some View {
        HStack(spacing: 10) {
            Button {
                store.beginBrowserLogin()
            } label: {
                Label("Browser Sign-In", systemImage: "globe")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(store.isBrowserLoginActive)
            .help("Sign in via browser and automatically create & activate profile")

            Button {
                editorMode = .create(presetName: nil)
            } label: {
                Label("Add", systemImage: "plus")
                    .font(.caption)
            }
            .buttonStyle(.borderless)

            Spacer()

            Button("Settings…") {
                openSettingsWindow()
            }
            .buttonStyle(.borderless)
            .font(.caption)

            Text("·")
                .foregroundStyle(.tertiary)
                .font(.caption)

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func openSettingsWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }
}
