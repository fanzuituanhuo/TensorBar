import SwiftUI

struct ToastMessage: Equatable, Sendable {
    let id: UUID
    let text: String

    init(_ text: String, id: UUID = UUID()) {
        self.id = id
        self.text = text
    }
}

enum ToastPlacement: Sendable {
    case top(inset: CGFloat = 8)
    case bottom(inset: CGFloat = 36)

    var alignment: Alignment {
        switch self {
        case .top: return .top
        case .bottom: return .bottom
        }
    }

    var edge: Edge {
        switch self {
        case .top: return .top
        case .bottom: return .bottom
        }
    }

    var inset: CGFloat {
        switch self {
        case .top(let inset), .bottom(let inset):
            return inset
        }
    }
}

enum ToastStyle: Sendable {
    case regular
    case compact

    var font: Font {
        switch self {
        case .regular: return TBTypography.label
        case .compact: return TBTypography.micro
        }
    }

    var horizontalPadding: CGFloat {
        switch self {
        case .regular: return 12
        case .compact: return 10
        }
    }

    var verticalPadding: CGFloat {
        switch self {
        case .regular: return 6
        case .compact: return 4
        }
    }
}

private struct ToastModifier: ViewModifier {
    @Binding var message: ToastMessage?
    let placement: ToastPlacement
    let style: ToastStyle
    let duration: Duration

    func body(content: Content) -> some View {
        content
            .overlay(alignment: placement.alignment) {
                if let message {
                    Text(message.text)
                        .font(style.font)
                        .foregroundStyle(TBColors.background)
                        .padding(.horizontal, style.horizontalPadding)
                        .padding(.vertical, style.verticalPadding)
                        .background(TBColors.available, in: Capsule())
                        .padding(Edge.Set(placement.edge), placement.inset)
                        .transition(.move(edge: placement.edge).combined(with: .opacity))
                        .allowsHitTesting(false)
                }
            }
            .animation(TBSpacing.transition, value: message)
            .task(id: message?.id) {
                guard message != nil else { return }
                do {
                    try await Task.sleep(for: duration)
                    message = nil
                } catch {
                    // Cancelled by a newer toast or view dismissal.
                }
            }
    }
}

extension View {
    func toast(
        _ message: Binding<ToastMessage?>,
        placement: ToastPlacement = .bottom(),
        style: ToastStyle = .regular,
        duration: Duration = .seconds(1.8)
    ) -> some View {
        modifier(
            ToastModifier(
                message: message,
                placement: placement,
                style: style,
                duration: duration
            )
        )
    }
}
