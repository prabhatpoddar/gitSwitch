# GitSwitcher

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey.svg)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange.svg)

A lightweight, native macOS menu bar app built with Swift and SwiftUI for instantly switching between Personal, Company, and custom Git profiles across **GitHub**, **GitLab**, and **Bitbucket**.

## Features

- **Menu Bar App (`MenuBarExtra`)**: Lives quietly in the macOS menu bar with a compact popover and no Dock icon (`LSUIElement`).
- **Multi-Provider One-Click Verified Switching**:
  1. Updates global Git identity (`git config --global user.name` and `git config --global user.email`).
  2. **GitHub**: Switches GitHub CLI authentication (`gh auth switch`) and ensures `git` delegates `https://github.com` (or GitHub Enterprise) credentials to `gh` (`gh auth setup-git`).
  3. **GitLab**: Switches GitLab CLI (`glab auth login --stdin`) using your Keychain PAT or verifies an active `glab` session, and updates `git credential` / `glab auth git-credential` for `gitlab.com` or self-hosted GitLab hosts.
  4. **Bitbucket**: Updates `git credential` (`osxkeychain`) for `bitbucket.org` or self-hosted Bitbucket hosts using your Keychain API Token / App Password (or switches Git identity cleanly for SSH users).
  5. Verifies `git` config, active CLI accounts, and `git credential fill` match the selected profile, then displays a verified status banner and sends a macOS notification.
- **Browser OAuth Sign-In**:
  - Click **Sign in with GitHub in Browser** (`gh auth login --web`) or **Sign in with GitLab in Browser** (`glab auth login --web`) to authenticate via browser OAuth and automatically populate your username, display name, email, and credentials.
- **Profile Management & Settings**:
  - Create, edit, and delete multiple profiles (with quick **Personal** and **Company** presets or custom profiles).
  - Configure a default profile (with optional switch-on-launch).
  - View live system identity status (`user.name`, `user.email`, `gh` active user, HTTPS credential user) and environment diagnostics (`git` / `gh` paths and versions).
- **Security & Privacy**:
  - Safe `Foundation.Process` execution with explicit argument arrays (no shell interpolation).
  - Optional tokens are stored exclusively in the **macOS Keychain** (`Security.framework`), never in plain text.
  - Non-sensitive profile metadata is stored locally in `~/Library/Application Support/GitSwitcher/profiles.json`.
  - Never overwrites `~/.ssh` or deletes existing CLI credentials.

## Requirements

- macOS 14.0 (Sonoma) or later
- Apple Silicon (`arm64`)
- Xcode 16+ (Swift 6 toolchain)
- `git` installed
- For GitHub profiles: [GitHub CLI (`gh`)](https://cli.github.com/) installed and authenticated:
  ```bash
  brew install gh
  gh auth login
  ```
- For GitLab profiles: [GitLab CLI (`glab`)](https://gitlab.com/gitlab-org/cli) (`brew install glab`) and/or a GitLab Personal Access Token stored in GitSwitcher's macOS Keychain
- For Bitbucket profiles: a Bitbucket API Token / App Password stored in GitSwitcher's macOS Keychain (optional if using SSH keys)

## Installation

### Homebrew (Recommended)

```bash
brew tap prabhatpoddar/tap
brew install --cask gitswitch
```

Or in a single command:

```bash
brew install --cask prabhatpoddar/tap/gitswitch
```

To upgrade later:

```bash
brew upgrade --cask gitswitch
```

> [!NOTE]
> Release builds are currently ad-hoc signed. The cask automatically clears the macOS quarantine attribute during installation; if Gatekeeper prompts on first launch, run:
> ```bash
> xattr -dr com.apple.quarantine /Applications/GitSwitcher.app
> ```

## Build & Run

### Option 1: Build with `xcodebuild`

If `xcode-select` points to Command Line Tools instead of Xcode, prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`:

```bash
# Build the Release .app bundle into ./build/Build/Products/Release/GitSwitcher.app
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project GitSwitcher.xcodeproj \
  -scheme GitSwitcher \
  -configuration Release \
  -derivedDataPath ./build \
  build
```

To install into `/Applications`:

```bash
cp -R ./build/Build/Products/Release/GitSwitcher.app /Applications/
open /Applications/GitSwitcher.app
```

### Option 2: Open in Xcode

```bash
open GitSwitcher.xcodeproj
```

Select the **GitSwitcher** scheme and press **Run (`Cmd+R`)**.

### Option 3: Regenerate with XcodeGen (Optional)

If you have [XcodeGen](https://github.com/yonaskolb/XcodeGen) installed and modify `project.yml`:

```bash
brew install xcodegen
xcodegen generate
```

## Running Tests

```bash
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  xcodebuild -project GitSwitcher.xcodeproj \
  -scheme GitSwitcher \
  -derivedDataPath ./build \
  test
```

## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](CONTRIBUTING.md) before opening a pull request.

## License

This project is licensed under the [MIT License](LICENSE).
