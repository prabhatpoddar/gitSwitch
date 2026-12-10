import AppKit
import Foundation
import Observation

/// Persistent configuration schema saved locally as JSON.
/// Sensitive credentials (tokens/passwords) are intentionally excluded and stored only in Keychain.
struct AppConfiguration: Codable, Equatable, Sendable {
    var profiles: [GitProfile]
    var defaultProfileID: UUID?
    var applyDefaultOnLaunch: Bool
    var notificationsEnabled: Bool

    static let empty = AppConfiguration(
        profiles: [],
        defaultProfileID: nil,
        applyDefaultOnLaunch: false,
        notificationsEnabled: true
    )
}

/// Optional metadata specifying which profile a browser OAuth sign-in should create or update.
struct BrowserLoginTarget: Equatable, Sendable {
    var existingProfileID: UUID?
    var preferredName: String?
    var setAsDefault: Bool?
    var provider: GitProvider
    var host: String?

    init(
        existingProfileID: UUID? = nil,
        preferredName: String? = nil,
        setAsDefault: Bool? = nil,
        provider: GitProvider = .github,
        host: String? = nil
    ) {
        self.existingProfileID = existingProfileID
        self.preferredName = preferredName
        self.setAsDefault = setAsDefault
        self.provider = provider
        self.host = host
    }
}

/// Central observable store for Git profiles, live system status, Keychain credentials, and switching.
@MainActor
@Observable
final class ProfileStore {
    private(set) var profiles: [GitProfile] = []
    var defaultProfileID: UUID? {
        didSet { persistConfiguration() }
    }
    var applyDefaultOnLaunch: Bool = false {
        didSet { persistConfiguration() }
    }
    var notificationsEnabled: Bool = true {
        didSet { persistConfiguration() }
    }

    private(set) var systemState: SystemGitState = .empty
    private(set) var bannerState: SwitchBannerState = .idle
    private(set) var browserLoginPhase: BrowserLoginPhase = .idle
    private(set) var switchingProfileID: UUID?
    private(set) var isRefreshing: Bool = false
    private(set) var keychainPresenceVersion: Int = 0

    private let configURL: URL
    private let cliService: GitCLIService
    private let keychain: KeychainStoring
    private let notifications: NotificationService
    private let openURL: @MainActor (URL) -> Void
    private let copyText: @MainActor (String) -> Void
    private var browserLoginTask: Task<Void, Never>?
    private var didOpenBrowserForCurrentLogin = false
    private var isBootstrapping = false

    init(
        configURL: URL? = nil,
        cliService: GitCLIService = GitCLIService(),
        keychain: KeychainStoring = KeychainService(),
        notifications: NotificationService? = nil,
        openURL: (@MainActor (URL) -> Void)? = nil,
        copyText: (@MainActor (String) -> Void)? = nil
    ) {
        self.configURL = configURL ?? Self.defaultConfigURL()
        self.cliService = cliService
        self.keychain = keychain
        self.notifications = notifications ?? NotificationService()
        self.openURL = openURL ?? { url in NSWorkspace.shared.open(url) }
        self.copyText = copyText ?? { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        loadConfiguration()
    }

    /// Profile that matches both live `git` identity and live `gh` active user.
    var activeProfile: GitProfile? {
        profiles.first { $0.matchesSystemState(systemState) }
    }

    /// Profile matching `git` identity only, used when `gh` is out of sync or unavailable.
    var gitMatchedProfile: GitProfile? {
        profiles.first { $0.matchesGitIdentity(systemState) }
    }

    var defaultProfile: GitProfile? {
        guard let defaultProfileID else { return nil }
        return profiles.first { $0.id == defaultProfileID }
    }

    // MARK: - Lifecycle & Refresh

    func bootstrap() async {
        await refreshSystemState()
        if applyDefaultOnLaunch, let defaultProfile {
            if activeProfile?.id != defaultProfile.id {
                await switchToProfile(defaultProfile)
            }
        }
    }

    func refreshSystemState() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        let latest = await cliService.fetchSystemState(additionalHosts: profiles.map(\.host))
        systemState = latest
        isRefreshing = false
    }

    // MARK: - Switching

    func switchToProfile(_ profile: GitProfile) async {
        guard switchingProfileID == nil else { return }

        switchingProfileID = profile.id
        bannerState = .switching(profileName: profile.name)

        let storedToken = try? keychain.readToken(for: profile.id)
        let result = await cliService.switchProfile(profile, token: storedToken)
        switchingProfileID = nil

        switch result {
        case .success(let verifiedState):
            systemState = verifiedState
            let message = "Switched to \(profile.name) (\(profile.accountUsername))"
            bannerState = .success(message: message)
            notifications.post(
                title: "GitSwitcher",
                body: message,
                enabled: notificationsEnabled
            )

        case .failure(let error):
            // Refresh live state so UI reflects actual `git` and provider CLI state even on partial failure.
            systemState = await cliService.fetchSystemState(additionalHosts: profiles.map(\.host))
            let detail = error.errorDescription ?? "Unknown error."
            bannerState = .error(
                title: error.title,
                detail: detail,
                suggestedCommand: error.suggestedTerminalCommand
            )
            notifications.post(
                title: "GitSwitcher: \(error.title)",
                body: detail,
                enabled: notificationsEnabled
            )
        }
    }

    func dismissBanner() {
        bannerState = .idle
    }

    // MARK: - Browser OAuth Sign-In

    var isBrowserLoginActive: Bool {
        switch browserLoginPhase {
        case .starting, .waitingForAuthorization, .fetchingProfileDetails:
            return true
        case .idle, .completed, .failed:
            return false
        }
    }

    /// Starts browser OAuth sign-in in the background (surviving popover dismissal).
    /// Once authorized, automatically saves/updates the profile, stores any Keychain token,
    /// and syncs global Git + provider CLI configuration.
    func beginBrowserLogin(
        target: BrowserLoginTarget = BrowserLoginTarget(),
        onSaved: (@MainActor (GitProfile) -> Void)? = nil
    ) {
        browserLoginTask?.cancel()
        browserLoginPhase = .starting(provider: target.provider)
        didOpenBrowserForCurrentLogin = false

        browserLoginTask = Task { [weak self] in
            guard let self else { return }

            let result = await self.cliService.loginWithBrowser(
                provider: target.provider,
                host: target.host,
                onPrompt: { [weak self] code, url in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let code {
                            self.copyText(code)
                        }
                        self.browserLoginPhase = .waitingForAuthorization(
                            provider: target.provider,
                            code: code,
                            verificationURL: url
                        )
                        if !self.didOpenBrowserForCurrentLogin {
                            self.didOpenBrowserForCurrentLogin = true
                            self.openURL(url)
                        }
                    }
                },
                onFetchingProfile: { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.browserLoginPhase = .fetchingProfileDetails(provider: target.provider)
                    }
                }
            )

            guard !Task.isCancelled else {
                self.browserLoginPhase = .idle
                return
            }

            switch result {
            case .success(let account):
                do {
                    let savedProfile = try self.upsertProfile(from: account, target: target)
                    self.browserLoginPhase = .completed(account)
                    await self.switchToProfile(savedProfile)
                    onSaved?(savedProfile)
                } catch {
                    self.browserLoginPhase = .failed(error.localizedDescription)
                }

            case .failure(let error):
                self.browserLoginPhase = .failed(error.errorDescription ?? error.title)
                self.notifications.post(
                    title: "GitSwitcher: Browser Sign-In Failed",
                    body: error.errorDescription ?? error.title,
                    enabled: self.notificationsEnabled
                )
            }
        }
    }

    func cancelBrowserLogin() {
        browserLoginTask?.cancel()
        browserLoginTask = nil
        browserLoginPhase = .idle
    }

    func clearFinishedBrowserLoginState() {
        guard !isBrowserLoginActive else { return }
        browserLoginPhase = .idle
    }

    private func upsertProfile(
        from account: BrowserAuthenticatedAccount,
        target: BrowserLoginTarget
    ) throws -> GitProfile {
        let existing: GitProfile? = {
            if let existingID = target.existingProfileID {
                return profiles.first { $0.id == existingID }
            }
            return profiles.first {
                $0.provider == account.provider
                    && $0.host.caseInsensitiveCompare(account.host) == .orderedSame
                    && $0.accountUsername.caseInsensitiveCompare(account.accountUsername) == .orderedSame
            }
        }()

        let trimmedPreferredName = target.preferredName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName: String
        if let trimmedPreferredName, !trimmedPreferredName.isEmpty {
            resolvedName = trimmedPreferredName
        } else if let existing {
            resolvedName = existing.name
        } else {
            resolvedName = suggestedProfileName(for: account.accountUsername)
        }

        let resolvedEmail = account.gitEmail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (existing?.gitEmail ?? "\(account.accountUsername)@users.noreply.\(account.host)")
            : account.gitEmail

        let profile = GitProfile(
            id: existing?.id ?? UUID(),
            name: resolvedName,
            provider: account.provider,
            host: account.host,
            gitUsername: account.gitUsername,
            gitEmail: resolvedEmail,
            accountUsername: account.accountUsername,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date()
        )

        let tokenUpdate: TokenUpdate = {
            if let token = account.token, !token.isEmpty {
                return .set(token)
            }
            return .unchanged
        }()

        try saveProfile(profile, tokenUpdate: tokenUpdate)

        if target.setAsDefault == true {
            defaultProfileID = profile.id
        } else if target.setAsDefault == false && defaultProfileID == profile.id {
            defaultProfileID = nil
        } else if defaultProfileID == nil && profiles.count == 1 {
            defaultProfileID = profile.id
        }

        return profile
    }

    func openVerificationURL(_ url: URL) {
        openURL(url)
    }

    func copyVerificationCode(_ code: String) {
        copyText(code)
    }

    func suggestedProfileName(for githubUsername: String) -> String {
        let existingNames = Set(profiles.map { $0.name.lowercased() })
        if !existingNames.contains("personal") {
            return "Personal"
        }
        if !existingNames.contains("company") {
            return "Company"
        }
        return githubUsername
    }

    // MARK: - Profile CRUD

    func saveProfile(_ profile: GitProfile, tokenUpdate: TokenUpdate = .unchanged) throws {
        var sanitized = profile.trimmed()
        if let validationError = sanitized.validationError() {
            throw GitSwitchError.invalidProfile(reason: validationError)
        }
        sanitized.updatedAt = Date()

        switch tokenUpdate {
        case .unchanged:
            break
        case .set(let token):
            try keychain.saveToken(token, for: sanitized.id)
            keychainPresenceVersion += 1
        case .clear:
            try keychain.deleteToken(for: sanitized.id)
            keychainPresenceVersion += 1
        }

        if let index = profiles.firstIndex(where: { $0.id == sanitized.id }) {
            profiles[index] = sanitized
        } else {
            profiles.append(sanitized)
        }
        persistConfiguration()
    }

    func deleteProfile(_ profile: GitProfile) {
        profiles.removeAll { $0.id == profile.id }
        if defaultProfileID == profile.id {
            defaultProfileID = nil
        }
        try? keychain.deleteToken(for: profile.id)
        keychainPresenceVersion += 1
        persistConfiguration()
    }

    func hasKeychainToken(for profileID: UUID) -> Bool {
        _ = keychainPresenceVersion
        return keychain.hasToken(for: profileID)
    }

    func deleteKeychainToken(for profileID: UUID) throws {
        try keychain.deleteToken(for: profileID)
        keychainPresenceVersion += 1
    }

    // MARK: - Persistence

    private func loadConfiguration() {
        isBootstrapping = true
        defer { isBootstrapping = false }

        guard FileManager.default.fileExists(atPath: configURL.path),
              let data = try? Data(contentsOf: configURL),
              let config = try? JSONDecoder().decode(AppConfiguration.self, from: data) else {
            return
        }

        profiles = config.profiles
        defaultProfileID = config.defaultProfileID
        applyDefaultOnLaunch = config.applyDefaultOnLaunch
        notificationsEnabled = config.notificationsEnabled
    }

    private func persistConfiguration() {
        guard !isBootstrapping else { return }

        let config = AppConfiguration(
            profiles: profiles,
            defaultProfileID: defaultProfileID,
            applyDefaultOnLaunch: applyDefaultOnLaunch,
            notificationsEnabled: notificationsEnabled
        )

        do {
            let directory = configURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(config)
            try data.write(to: configURL, options: [.atomic])
        } catch {
            // Keep running cleanly; surface disk errors only if explicitly triggered.
        }
    }

    private static func defaultConfigURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("GitSwitcher", isDirectory: true)
            .appendingPathComponent("profiles.json")
    }
}

/// Represents how a profile editor intends to update the optional Keychain credential.
enum TokenUpdate: Equatable, Sendable {
    case unchanged
    case set(String)
    case clear
}
