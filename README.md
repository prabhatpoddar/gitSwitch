# GitSwitcher

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform: macOS 14+](https://img.shields.io/badge/platform-macOS%2014%2B-lightgrey.svg)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange.svg)

A lightweight, native macOS menu bar app built with Swift and SwiftUI for instantly switching between Personal, Company, and custom Git and GitHub CLI (`gh`) profiles.

## Features

- **Menu Bar App (`MenuBarExtra`)**: Lives quietly in the macOS menu bar with a compact popover and no Dock icon (`LSUIElement`).
- **One-Click Verified Switching**:
  1. Updates global Git identity (`git config --global user.name` and `git config --global user.email`).
  2. Switches GitHub CLI authentication (`gh auth switch --user USERNAME`).
  3. Ensures `git` delegates `https://github.com` credentials to `gh` (`gh auth setup-git --hostname github.com`) instead of stale macOS Keychain entries.
  4. Verifies `git` config, `gh auth status`, and `git credential fill` for `github.com` all match the selected profile.
  5. Displays a verified status banner and sends a macOS notification.
- **Browser OAuth Sign-In**:
  - Click **Sign in with GitHub in Browser** to authenticate via GitHub's OAuth device flow (`gh auth login --web`), copy the one-time code, open `github.com/login/device`, and automatically populate your GitHub username, display name, verified primary email, and Keychain token.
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
- `git` and [GitHub CLI (`gh`)](https://cli.github.com/) installed and authenticated:
  ```bash
  brew install gh
  gh auth login
  ```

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
