import CoreText
import SwiftUI

enum WorkspaceTypography {
    private static let names = ["iAWriterQuattroS-Regular", "iAWriterQuattroS-Bold"]
    private static let registered: Set<String> = Set(names.filter { name in
        guard let url = Bundle.main.url(forResource: name, withExtension: "ttf", subdirectory: "WorkspaceFonts"),
              let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
              let descriptor = descriptors.first,
              CTFontDescriptorCopyAttribute(descriptor, kCTFontNameAttribute) as? String == name else { return false }
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    })

    static func font(_ size: CGFloat, emphasized: Bool = false) -> Font {
        let name = names[emphasized ? 1 : 0]
        if registered.contains(name) { return .custom(name, fixedSize: size) }
        return .system(size: size, weight: emphasized ? .semibold : .regular)
    }
}

/// Use the content width after navigation and cap fullscreen growth.
struct TaskWorkspaceMetrics {
    let compact: Bool
    let sidebarWidth: CGFloat
    let contentWidth: CGFloat
    private let progress: CGFloat

    init(width: CGFloat) {
        compact = width < 920
        sidebarWidth = compact ? 0 : 230 + 66 * min(max((width - 920) / 1_040, 0), 1)
        contentWidth = width - (compact ? 0 : sidebarWidth + 1)
        progress = min(max((contentWidth - 550) / 1_100, 0), 1)
    }

    var contentMaximum: CGFloat { 1_800 }
    var inset: CGFloat { scale(20, 46) }
    var sidebarInset: CGFloat { scale(16, 23) }
    var sectionGap: CGFloat { scale(18, 32) }
    var headerGap: CGFloat { scale(14, 24) }
    var lineGap: CGFloat { scale(3, 6) }
    var itemGap: CGFloat { scale(8, 12) }
    var controlGap: CGFloat { scale(10, 18) }
    var controlHeight: CGFloat { scale(34, 46) }
    var sidebarRow: CGFloat { scale(37, 50) }
    var row: CGFloat { scale(40, 56) }
    var rowInset: CGFloat { scale(12, 21) }
    var rowVerticalInset: CGFloat { scale(9, 14) }
    var indent: CGFloat { scale(15, 22) }
    var boardLaneGap: CGFloat { scale(14, 24) }
    var boardLaneWidth: CGFloat { scale(240, 320) }
    var boardHeadingGap: CGFloat { scale(12, 18) }
    var boardCardGap: CGFloat { scale(13, 17) }
    var boardCardInset: CGFloat { scale(12, 17) }
    var boardCardVerticalInset: CGFloat { scale(10, 14) }
    var boardBranchIndent: CGFloat { scale(10, 14) }
    var boardGroupHeadingGap: CGFloat { scale(4, 6) }
    var boardTitleGap: CGFloat { scale(5, 7) }
    var boardMetadataGap: CGFloat { scale(2, 4) }
    var boardMetadataFont: Font { .system(size: scale(12, 14)) }
    var detailWidth: CGFloat { scale(720, 920) }
    var searchWidth: CGFloat { scale(330, 520) }
    var priorityWidth: CGFloat { scale(60, 78) }
    var taskSize: CGFloat { scale(15, 19) }
    var smallSymbolSize: CGFloat { scale(11, 14) }
    var nativeControlSize: ControlSize { progress >= 0.6 ? .large : .regular }
    var titleSize: CGFloat { scale(29, 38) }
    var headingSize: CGFloat { scale(17, 21) }
    var title: Font { WorkspaceTypography.font(titleSize, emphasized: true) }
    var heading: Font { WorkspaceTypography.font(headingSize, emphasized: true) }
    var task: Font { WorkspaceTypography.font(taskSize) }
    var supporting: Font { WorkspaceTypography.font(scale(13, 16)) }
    var supportingEmphasized: Font { WorkspaceTypography.font(scale(13, 16), emphasized: true) }
    var formControl: Font { WorkspaceTypography.font(scale(14, 17)) }

    private func scale(_ minimum: CGFloat, _ maximum: CGFloat) -> CGFloat {
        minimum + (maximum - minimum) * progress
    }
}

extension DesignTokens {
    static let workspaceSidebar = Color(white: 0.10)
    static let workspaceCard = Color(white: 0.17)
    static let workspaceSelection = Color(white: 0.19)

    static var sessionTitleFont: Font { WorkspaceTypography.font(20, emphasized: true) }
    static var sessionSupportingFont: Font { WorkspaceTypography.font(13) }

    static func sessionCountdownFont(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light).monospacedDigit()
    }

    static func workspaceStatus(_ status: TaskStatus) -> (symbol: String, tint: Color) {
        switch status {
        case .toDo: ("circle", .secondary)
        case .inProgress: ("circle.lefthalf.filled", Color(red: 0.57, green: 0.68, blue: 0.77))
        case .blocked: ("minus.circle", Color(red: 0.75, green: 0.67, blue: 0.52))
        case .done: ("checkmark.circle", Color(red: 0.57, green: 0.71, blue: 0.62))
        case .dropped: ("xmark.circle", .secondary)
        }
    }
}

struct WorkspaceNavigationHighlight: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if active {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.white.opacity(0.72), lineWidth: 1.5)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct WorkspaceQuietHover: ViewModifier {
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if hovered {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(.white.opacity(0.07))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .onHover { hovered = $0 }
    }
}

struct WorkspaceFocusActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    let metrics: TaskWorkspaceMetrics

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6)
        let red = DesignTokens.focusRing
        return configuration.label
            .font(metrics.supportingEmphasized)
            .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            .padding(.horizontal, metrics.rowInset)
            .frame(minHeight: metrics.controlHeight - 4)
            .background(isEnabled ? red.opacity(configuration.isPressed ? 0.23 : 0.12)
                                  : .white.opacity(0.06), in: shape)
            .overlay {
                shape.strokeBorder(isEnabled ? red.opacity(configuration.isPressed ? 0.9 : 0.74) : .clear)
                    .allowsHitTesting(false)
            }
            .frame(minHeight: metrics.controlHeight)
    }
}
