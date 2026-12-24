import SwiftUI

// Owner: checks builder (feature/checks).

/// The collapsible Checks section under the session list, next to Modules. Like Modules it sits outside the List,
/// so its rows never take part in session selection. Hidden while there are no checks.
struct ChecksSidebarSection: View {
    @ObservedObject private var library = CheckLibrary.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var isHoveringHeader = false

    private static let rowHeight: CGFloat = 34
    private static let maxVisibleRows = 4

    var body: some View {
        if !library.checks.isEmpty {
            VStack(spacing: 0) {
                Divider()
                header
                if !settings.checksCollapsed {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(library.checks) { check in
                                CheckSidebarRow(check: check)
                                    .frame(height: Self.rowHeight)
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                    .frame(height: CGFloat(min(library.checks.count, Self.maxVisibleRows)) * Self.rowHeight)
                    .padding(.bottom, 6)
                }
            }
        }
    }

    private var header: some View {
        Button {
            settings.checksCollapsed.toggle()
        } label: {
            HStack(spacing: 4) {
                Text("Checks")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                if settings.checksCollapsed, let attention = attentionCount, attention > 0 {
                    Text("\(attention) failed")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(settings.checksCollapsed ? 0 : 90))
                    .opacity(isHoveringHeader || settings.checksCollapsed ? 1 : 0)
            }
            .padding(.horizontal, 18)
            .frame(height: 26)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHoveringHeader = $0 }
        .help(settings.checksCollapsed ? "Show checks" : "Hide checks")
        .accessibilityLabel(settings.checksCollapsed ? "Checks, collapsed" : "Checks, expanded")
    }

    /// Turned-on checks whose last run failed, shown while collapsed so a failure is never hidden.
    private var attentionCount: Int? {
        library.checks.filter { $0.config.enabled && !$0.isRunning && ($0.lastRun.map { $0.status != .ok } ?? false) }.count
    }
}

private struct CheckSidebarRow: View {
    let check: CheckInfo
    @State private var isHovering = false

    var body: some View {
        Button {
            ChecksWindowController.shared.present(selecting: check.id)
        } label: {
            HStack(spacing: 6) {
                CheckStatusIcon(check: check)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(check.name)
                        .lineLimit(1)
                    Text(CheckText.status(of: check))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .opacity(check.config.enabled ? 1 : 0.6)
            .background {
                if isHovering {
                    RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06))
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Show \(check.name) in the Checks window")
        .contextMenu {
            Button("Run Now") { CheckActions.runNow(check) }
                .disabled(check.isRunning)
            Button(check.config.enabled ? "Turn Off" : "Turn On") { CheckActions.setEnabled(check, !check.config.enabled) }
            Divider()
            Button("Show in Checks Window") { ChecksWindowController.shared.present(selecting: check.id) }
        }
    }
}
