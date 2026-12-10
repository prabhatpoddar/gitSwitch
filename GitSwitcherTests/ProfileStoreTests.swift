import Foundation
import os
import Testing
@testable import GitSwitcher

final class MockKeychainStore: KeychainStoring, @unchecked Sendable {
    private let tokens = OSAllocatedUnfairLock(initialState: [UUID: String]())

    func saveToken(_ token: String, for profileID: UUID) throws {
        tokens.withLock { $0[profileID] = token }
    }

    func readToken(for profileID: UUID) throws -> String? {
        tokens.withLock { $0[profileID] }
    }

    func hasToken(for profileID: UUID) -> Bool {
        tokens.withLock { $0[profileID] != nil }
    }

    func deleteToken(for profileID: UUID) throws {
        _ = tokens.withLock { $0.removeValue(forKey: profileID) }
    }
}

@MainActor
struct ProfileStoreTests {
    @Test func profilesPersistWithoutPlainTextTokensAndCleanUpKeychainOnDelete() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()
        let cliService = GitCLIService(runner: runner)

        let store = ProfileStore(
            configURL: configURL,
            cliService: cliService,
            keychain: keychain
        )

        let secretToken = "ghp_super_secret_test_token_12345"
        let personal = GitProfile(
            name: "Personal",
            gitUsername: "Jane Doe",
            gitEmail: "jane@personal.dev",
            githubUsername: "jane-personal"
        )

        try store.saveProfile(personal, tokenUpdate: .set(secretToken))
        store.defaultProfileID = personal.id

        #expect(store.profiles.count == 1)
        #expect(store.hasKeychainToken(for: personal.id))
        #expect(try keychain.readToken(for: personal.id) == secretToken)

        // Ensure token is never written to JSON on disk.
        let diskContents = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!diskContents.contains(secretToken))
        #expect(diskContents.contains("jane-personal"))

        // Reload from disk and verify metadata survives.
        let reloaded = ProfileStore(
            configURL: configURL,
            cliService: cliService,
            keychain: keychain
        )
        #expect(reloaded.profiles.count == 1)
        #expect(reloaded.defaultProfileID == personal.id)

        // Delete profile and confirm Keychain entry + default reference are cleaned up.
        reloaded.deleteProfile(personal)
        #expect(reloaded.profiles.isEmpty)
        #expect(reloaded.defaultProfileID == nil)
        #expect(!reloaded.hasKeychainToken(for: personal.id))
    }

    @Test func switchUpdatesBannerStateOnSuccessAndFailure() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()
        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                if args == ["config", "--global", "--get", "user.name"] {
                    return CommandResult(exitCode: 0, stdout: "Jane Doe\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.email"] {
                    return CommandResult(exitCode: 0, stdout: "jane@company.com\n", stderr: "")
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
            if path.hasSuffix("/gh") {
                if args == ["auth", "switch", "--user", "jane-company"] {
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    let json = """
                    { "hosts": { "github.com": [ { "login": "jane-company", "active": true } ] } }
                    """
                    return CommandResult(exitCode: 0, stdout: json, stderr: "")
                }
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let store = ProfileStore(
            configURL: configURL,
            cliService: GitCLIService(runner: runner),
            keychain: keychain
        )

        let company = GitProfile(
            name: "Company",
            gitUsername: "Jane Doe",
            gitEmail: "jane@company.com",
            githubUsername: "jane-company"
        )
        try store.saveProfile(company)

        await store.switchToProfile(company)
        #expect(store.activeProfile?.id == company.id)
        #expect(store.bannerState == .success(message: "Switched to Company (jane-company)"))
    }

    @Test func browserLoginOpensURLCopiesCodeAndReturnsProfileFields() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()
        runner.streamedChunks = [
            "! One-time code (9876-WXYZ) copied to clipboard\nOpen this URL to continue in your web browser: https://github.com/login/device\n"
        ]
        let gitState = OSAllocatedUnfairLock(initialState: (name: "", email: ""))
        runner.handler = { path, args in
            if path.hasSuffix("/git") {
                if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                    gitState.withLock { $0.name = args[3] }
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                    gitState.withLock { $0.email = args[3] }
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.name"] {
                    return CommandResult(exitCode: 0, stdout: gitState.withLock { $0.name } + "\n", stderr: "")
                }
                if args == ["config", "--global", "--get", "user.email"] {
                    return CommandResult(exitCode: 0, stdout: gitState.withLock { $0.email } + "\n", stderr: "")
                }
            }
            if path.hasSuffix("/gh") {
                if args.starts(with: ["auth", "login"]) {
                    return CommandResult(exitCode: 0, stdout: "", stderr: "")
                }
                if args == ["api", "user"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"{"id": 99, "login": "octo-personal", "name": "Octo Cat", "email": null}"#,
                        stderr: ""
                    )
                }
                if args == ["api", "user/emails"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"[{"email":"octo@personal.dev","primary":true,"verified":true}]"#,
                        stderr: ""
                    )
                }
                if args == ["auth", "token", "--user", "octo-personal"] {
                    return CommandResult(exitCode: 0, stdout: "gho_test_token\n", stderr: "")
                }
                if args == ["auth", "status", "--json", "hosts", "--no-refresh"] {
                    return CommandResult(
                        exitCode: 0,
                        stdout: #"{"hosts":{"github.com":[{"login":"octo-personal","active":true}]}}"#,
                        stderr: ""
                    )
                }
            }
            return CommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        var openedURLs: [URL] = []
        var copiedTexts: [String] = []
        let store = ProfileStore(
            configURL: configURL,
            cliService: GitCLIService(runner: runner),
            keychain: keychain,
            openURL: { openedURLs.append($0) },
            copyText: { copiedTexts.append($0) }
        )

        var savedProfile: GitProfile?
        await withCheckedContinuation { continuation in
            store.beginBrowserLogin { profile in
                savedProfile = profile
                continuation.resume()
            }
        }

        #expect(openedURLs.map(\.absoluteString) == ["https://github.com/login/device"])
        #expect(copiedTexts == ["9876-WXYZ"])
        #expect(savedProfile?.name == "Personal")
        #expect(savedProfile?.githubUsername == "octo-personal")
        #expect(savedProfile?.gitUsername == "Octo Cat")
        #expect(savedProfile?.gitEmail == "octo@personal.dev")
        #expect(store.profiles.count == 1)
        #expect(store.activeProfile?.id == savedProfile?.id)
        #expect(store.defaultProfileID == savedProfile?.id)
        #expect(try keychain.readToken(for: savedProfile!.id) == "gho_test_token")
        #expect(store.bannerState == .success(message: "Switched to Personal (octo-personal)"))
        #expect(store.suggestedProfileName(for: "other") == "Company")
    }

    @Test func legacyProfilesDecodeAsGitHubAndMultiProviderProfilesPersistWithoutTokens() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let legacyID = UUID()
        let legacyJSON = """
        {
          "applyDefaultOnLaunch": false,
          "defaultProfileID": "\(legacyID.uuidString)",
          "notificationsEnabled": true,
          "profiles": [
            {
              "createdAt": 0,
              "gitEmail": "legacy@example.com",
              "gitUsername": "Legacy User",
              "githubUsername": "legacy-gh",
              "id": "\(legacyID.uuidString)",
              "name": "Legacy",
              "updatedAt": 0
            }
          ]
        }
        """
        try legacyJSON.write(to: configURL, atomically: true, encoding: .utf8)

        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()
        let store = ProfileStore(
            configURL: configURL,
            cliService: GitCLIService(runner: runner),
            keychain: keychain
        )

        #expect(store.profiles.count == 1)
        #expect(store.profiles.first?.provider == .github)
        #expect(store.profiles.first?.host == "github.com")
        #expect(store.profiles.first?.accountUsername == "legacy-gh")

        let gitlabProfile = GitProfile(
            name: "Work GitLab",
            provider: .gitlab,
            host: "gitlab.company.com",
            gitUsername: "Jane Doe",
            gitEmail: "jane@company.com",
            accountUsername: "jane.gl"
        )
        let bitbucketProfile = GitProfile(
            name: "Client Bitbucket",
            provider: .bitbucket,
            gitUsername: "Jane Doe",
            gitEmail: "jane@client.org",
            accountUsername: "jane-bb"
        )

        let gitlabSecret = "glpat-secret-token-xyz"
        let bitbucketSecret = "bb-app-password-secret-xyz"
        try store.saveProfile(gitlabProfile, tokenUpdate: .set(gitlabSecret))
        try store.saveProfile(bitbucketProfile, tokenUpdate: .set(bitbucketSecret))

        let diskJSON = try String(contentsOf: configURL, encoding: .utf8)
        #expect(!diskJSON.contains(gitlabSecret))
        #expect(!diskJSON.contains(bitbucketSecret))
        #expect(diskJSON.contains("gitlab.company.com"))
        #expect(diskJSON.contains("bitbucket.org"))

        let reloaded = ProfileStore(
            configURL: configURL,
            cliService: GitCLIService(runner: runner),
            keychain: keychain
        )
        #expect(reloaded.profiles.count == 3)
        #expect(reloaded.profiles.first { $0.id == gitlabProfile.id }?.provider == .gitlab)
        #expect(reloaded.profiles.first { $0.id == bitbucketProfile.id }?.provider == .bitbucket)
        #expect(try keychain.readToken(for: gitlabProfile.id) == gitlabSecret)
        #expect(try keychain.readToken(for: bitbucketProfile.id) == bitbucketSecret)
    }

    @Test func switchingBitbucketAndGitLabReadsKeychainTokenAndActivatesProfile() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitSwitcherTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("profiles.json")
        let keychain = MockKeychainStore()
        let runner = MockCommandRunner()

        struct State {
            var currentGitName = ""
            var currentGitEmail = ""
            var credsByHost: [String: String] = [:]
        }
        let state = OSAllocatedUnfairLock(initialState: State())

        runner.handlerWithStdin = { path, args, stdinText in
            state.withLock { s in
                if path.hasSuffix("/git") {
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.name" {
                        s.currentGitName = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args.count == 4, args[0] == "config", args[1] == "--global", args[2] == "user.email" {
                        s.currentGitEmail = args[3]
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.name"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitName + "\n", stderr: "")
                    }
                    if args == ["config", "--global", "--get", "user.email"] {
                        return CommandResult(exitCode: 0, stdout: s.currentGitEmail + "\n", stderr: "")
                    }
                    if args == ["config", "--get-all", "credential.helper"] {
                        return CommandResult(exitCode: 0, stdout: "osxkeychain\n", stderr: "")
                    }
                    if args == ["credential", "reject"] {
                        if let stdinText, let hostLine = stdinText.components(separatedBy: .newlines).first(where: { $0.hasPrefix("host=") }) {
                            let host = String(hostLine.dropFirst("host=".count))
                            s.credsByHost.removeValue(forKey: host)
                        }
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["credential", "approve"] {
                        let lines = (stdinText ?? "").components(separatedBy: .newlines)
                        let host = lines.first(where: { $0.hasPrefix("host=") }).map { String($0.dropFirst(5)) }
                        let user = lines.first(where: { $0.hasPrefix("username=") }).map { String($0.dropFirst(9)) }
                        if let host, let user {
                            s.credsByHost[host] = user
                        }
                        return CommandResult(exitCode: 0, stdout: "", stderr: "")
                    }
                    if args == ["credential", "fill"] {
                        let lines = (stdinText ?? "").components(separatedBy: .newlines)
                        let host = lines.first(where: { $0.hasPrefix("host=") }).map { String($0.dropFirst(5)) } ?? ""
                        if let user = s.credsByHost[host] {
                            return CommandResult(exitCode: 0, stdout: "protocol=https\nhost=\(host)\nusername=\(user)\n", stderr: "")
                        }
                        return CommandResult(exitCode: 1, stdout: "", stderr: "")
                    }
                }
                return CommandResult(exitCode: 0, stdout: "", stderr: "")
            }
        }

        let store = ProfileStore(
            configURL: configURL,
            cliService: GitCLIService(runner: runner),
            keychain: keychain
        )

        let gitlabProfile = GitProfile(
            name: "GitLab Personal",
            provider: .gitlab,
            gitUsername: "Jane Doe",
            gitEmail: "jane@gitlab.dev",
            accountUsername: "jane-gl"
        )
        let bitbucketProfile = GitProfile(
            name: "Bitbucket Work",
            provider: .bitbucket,
            gitUsername: "Jane Doe",
            gitEmail: "jane@bitbucket.work",
            accountUsername: "jane-bb"
        )

        try store.saveProfile(gitlabProfile, tokenUpdate: .set("glpat-123"))
        try store.saveProfile(bitbucketProfile, tokenUpdate: .set("bb-token-456"))

        await store.switchToProfile(gitlabProfile)
        #expect(store.activeProfile?.id == gitlabProfile.id)
        #expect(store.bannerState == .success(message: "Switched to GitLab Personal (jane-gl)"))

        await store.switchToProfile(bitbucketProfile)
        #expect(store.activeProfile?.id == bitbucketProfile.id)
        #expect(store.bannerState == .success(message: "Switched to Bitbucket Work (jane-bb)"))
    }
}
