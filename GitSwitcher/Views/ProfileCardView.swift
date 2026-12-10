import SwiftUI

/// Compact rounded profile card shown in the menu-bar popover.
struct ProfileCardView: View {
    let profile: GitProfile
    let isActive: Bool
    let isGitOnlyMatched: Bool
    let isDefault: Bool
    let isSwitching: Bool
    let hasKeychainToken: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                indicatorView

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(profile.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if isDefault {
                            Text("Default")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.16), in: Capsule())
                                .foregroundStyle(.secondary)
                        }

                        if hasKeychainToken {
                            Image(systemName: "key.fill")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .help("Token stored in macOS Keychain")
                        }

                        Spacer(minLength: 4)

                        if isActive {
                            Text("Active")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.16), in: Capsule())
                                .foregroundStyle(.green)
                        } else if isGitOnlyMatched {
                            Text("Git Only")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.16), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }

                    Text("\(profile.gitUsername) · \(profile.gitEmail)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        HStack(spacing: 4) {
                            ProviderIconView(provider: profile.provider, size: 11)
                            Text(profile.provider.displayName)
                        }
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(providerBadgeColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(providerBadgeColor)

                        Text(accountSubtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.caption)
                        .foregroundStyle(isHovered ? .primary : .tertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Edit \(profile.name)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .background(cardBackground)
            .overlay(cardBorder)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isSwitching)
        .onHover { hovering in
            isHovered = hovering
        }
    }

    @ViewBuilder
    private var indicatorView: some View {
        if isSwitching {
            ProgressView()
                .controlSize(.small)
                .frame(width: 18, height: 18)
        } else if isActive {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16))
                .foregroundStyle(.green)
                .frame(width: 18, height: 18)
        } else {
            Image(systemName: "circle")
                .font(.system(size: 16))
                .foregroundStyle(isHovered ? .primary : .tertiary)
                .frame(width: 18, height: 18)
        }
    }

    private var providerBadgeColor: Color {
        switch profile.provider {
        case .github:
            return .secondary
        case .gitlab:
            return .orange
        case .bitbucket:
            return .blue
        }
    }

    private var accountSubtitle: String {
        if profile.host != profile.provider.defaultHost {
            return "\(profile.accountUsername) @ \(profile.host)"
        }
        return "\(profile.provider.shortLabel): \(profile.accountUsername)"
    }

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(
                isActive
                    ? Color.green.opacity(0.08)
                    : (isHovered ? Color(nsColor: .controlBackgroundColor) : Color(nsColor: .controlBackgroundColor).opacity(0.65))
            )
    }

    private var cardBorder: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(
                isActive
                    ? Color.green.opacity(0.45)
                    : (isHovered ? Color.primary.opacity(0.18) : Color.primary.opacity(0.08)),
                lineWidth: 1
            )
    }
}
