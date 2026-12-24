import Foundation

/// How the sidebar orders sessions. In every order a project's sessions stay together under its header, and the
/// Older section stays at the bottom.
enum SidebarSort: String, CaseIterable {
    /// Waiting for input first, then finished and unseen, each oldest first, then assistants idle at their prompt,
    /// then the ones still working. Within the last two, the order they were opened in.
    case attention
    /// Typed into, printing or on screen most recently first.
    case recent
    /// Projects by name, sessions by name within each.
    case name
    /// The order sessions were opened in. Nothing moves by itself.
    case opened

    var title: String {
        switch self {
        case .attention: return "Needs Attention"
        case .recent: return "Recently Active"
        case .name: return "Name"
        case .opened: return "Order Opened"
        }
    }
}
