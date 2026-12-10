# GitSwitcher

A lightweight, native macOS menu bar app built with Swift and SwiftUI for instantly switching between Personal, Company, and custom Git/GitHub CLI profiles.

## Features

- **Menu Bar App (`MenuBarExtra`)**: Lives quietly in the macOS menu bar with a compact popup and no Dock icon (`LSUIElement`).
- **One-Click Switching**:
  1. Updates global Git identity (`git config --global user.name` and `git config --global user.email`).
  2. Switches GitHub CLI authentication (`gh auth switch --user USERNAME`).
  3. Verifies both Git config and `gh auth status` match the selected profile.
  4. Displays a verified success or actionable error banner and macOS notification.
- **Browser OAuth Sign-In**:
  - Click **Sign in with GitHub in Browser** to authenticate via GitHub's OAuth device flow (`gh auth login --web`), copy the one-time code, open `github.com/login/device`, and automatically populate your GitHub username, Git display name, verified primary email, and Keychain credential without manual typing.
- **Profile Management & Settings**:
  - Create, edit, and delete multiple profiles (with quick `Personal` and `Company` presets or manual entry).
  - Configure a default profile (with optional switch-on-launch).
  - Live system identity status and environment diagnostics (`git` / `gh` paths & versions).
- **Security**:
  - Safe `Foundation.Process` execution with explicit argument arrays (no shell interpolation).
  - Optional tokens are stored exclusively in the **macOS Keychain** (`Security.framework`), never in plain text.
  - Non-sensitive profile metadata is stored locally in `~/Library/Application Support/GitSwitcher/profiles.json`.
  - Never overwrites `~/.ssh` or deletes existing CLI credentials.

## Requirements

- macOS 14.0 (Sonoma) or later
- Apple Silicon (M1/M2/M3/M4)
- Xcode 16+ (or Swift 6 toolchain)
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

If you have [XcodeGen](https://github.com/yonaskolb/XcodeGen) installed and prefer regenerating the `.xcodeproj` from `project.yml`:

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
