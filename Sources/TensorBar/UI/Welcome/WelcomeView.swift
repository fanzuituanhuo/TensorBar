import SwiftUI
import TensorBarCore

struct WelcomeView: View {
    let store: GPUStore
    let onGetStarted: () -> Void

    @State private var currentPage: Int = 0
    @State private var appeared: Bool = false

    // Reference dark palette matching the TensorBar Setup visual spec
    private let bgColor = Color(red: 0.082, green: 0.086, blue: 0.102)          // #15161A
    private let cardFill = Color(red: 0.137, green: 0.149, blue: 0.180)         // #23262E
    private let cardBorder = Color(red: 0.400, green: 0.435, blue: 0.514)       // #666F83
    private let accentBlue = Color(red: 0.486, green: 0.631, blue: 0.980)       // #7CA1FA
    private let traceBlue = Color(red: 0.376, green: 0.490, blue: 0.776)        // #607DC6
    private let textPrimary = Color(red: 0.949, green: 0.957, blue: 0.973)      // #F2F4F8
    private let textSecondary = Color(red: 0.580, green: 0.612, blue: 0.675)    // #949CAC
    private let pinGray = Color(red: 0.643, green: 0.671, blue: 0.729)          // #A4ABBA
    private let barGray = Color(red: 0.788, green: 0.808, blue: 0.847)          // #C9CED8

    var body: some View {
        ZStack {
            bgColor.ignoresSafeArea()

            VStack(spacing: 0) {
                // Top-right window label (macOS traffic lights sit on top-left via hiddenTitleBar)
                HStack {
                    Spacer()
                    Text("TensorBar Setup")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(textPrimary.opacity(0.82))
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                // Hero circuit + dot matrix + TensorBar chip icon
                heroGraphicView
                    .frame(height: 280)
                    .padding(.top, 4)

                // Center headline block
                VStack(spacing: 10) {
                    Text(pageTitle)
                        .font(.system(size: 27, weight: .semibold, design: .default))
                        .foregroundStyle(textPrimary)
                        .tracking(-0.3)

                    Text(pageSubtitle)
                        .font(.system(size: 15.5, weight: .medium, design: .default))
                        .foregroundStyle(accentBlue)

                    Text(pageDescription)
                        .font(.system(size: 13.5, weight: .regular, design: .default))
                        .foregroundStyle(textSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 2)
                }
                .padding(.horizontal, 44)
                .padding(.top, 8)

                // Feature rows (left-aligned, matching reference layout)
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(pageFeatures, id: \.title) { feature in
                        HStack(spacing: 12) {
                            Image(systemName: feature.symbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(accentBlue)
                                .frame(width: 20, alignment: .center)

                            Text(feature.title)
                                .font(.system(size: 14, weight: .regular))
                                .foregroundStyle(textPrimary.opacity(0.92))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 26)
                .padding(.top, 28)

                Spacer(minLength: 18)

                // Pagination dots
                HStack(spacing: 9) {
                    ForEach(0..<3, id: \.self) { index in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                currentPage = index
                            }
                        } label: {
                            Circle()
                                .fill(currentPage == index ? accentBlue : textSecondary.opacity(0.45))
                                .frame(width: 6, height: 6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 10)

                // Bottom-right Get Started pill button (plus subtle Next link when browsing pages)
                HStack(spacing: 12) {
                    if currentPage < 2 {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                currentPage += 1
                            }
                        } label: {
                            Text("Next Page")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(textSecondary)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Button(action: finishWelcome) {
                        HStack(spacing: 8) {
                            Text("Get Started")
                                .font(.system(size: 13.5, weight: .semibold))
                            Image(systemName: "arrow.right")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(bgColor)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(textPrimary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.return, modifiers: [])
                }
                .padding(.horizontal, 20)

                // Footer tagline
                Text("Native. Lightweight. Open Source.")
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(textSecondary.opacity(0.9))
                    .padding(.top, 8)
                    .padding(.bottom, 18)
            }
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 6)
        }
        .frame(width: 680, height: 650)
        .preferredColorScheme(.dark)
        .onAppear {
            withAnimation(.easeOut(duration: 0.22)) {
                appeared = true
            }
        }
        .onExitCommand {
            finishWelcome()
        }
    }

    // MARK: - Hero Vector Graphic

    private var heroGraphicView: some View {
        ZStack {
            // Subtle dot matrix + symmetric circuit & telemetry waveform traces
            Canvas { context, size in
                let midX = size.width / 2
                let midY = size.height / 2

                // 1. Dot grid background
                let cols = 13
                let rows = 6
                let xMargin: CGFloat = 34
                let yMargin: CGFloat = 24
                let xStep = (size.width - xMargin * 2) / CGFloat(cols - 1)
                let yStep = (size.height - yMargin * 2) / CGFloat(rows - 1)

                for r in 0..<rows {
                    for c in 0..<cols {
                        let x = xMargin + CGFloat(c) * xStep
                        let y = yMargin + CGFloat(r) * yStep
                        let dotRect = CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)
                        context.fill(
                            Path(ellipseIn: dotRect),
                            with: .color(textSecondary.opacity(0.24))
                        )
                    }
                }

                // 2. Upper symmetric circuit trace
                let upperY = midY - 62
                let upperDropY = midY - 30
                var upperLeft = Path()
                upperLeft.move(to: CGPoint(x: 16, y: upperY))
                upperLeft.addLine(to: CGPoint(x: midX - 154, y: upperY))
                upperLeft.addLine(to: CGPoint(x: midX - 122, y: upperDropY))
                upperLeft.addLine(to: CGPoint(x: midX - 78, y: upperDropY))

                var upperRight = Path()
                upperRight.move(to: CGPoint(x: midX + 78, y: upperDropY))
                upperRight.addLine(to: CGPoint(x: midX + 122, y: upperDropY))
                upperRight.addLine(to: CGPoint(x: midX + 154, y: upperY))
                upperRight.addLine(to: CGPoint(x: size.width - 16, y: upperY))

                // 3. Lower symmetric waveform peak trace
                let lowerY = midY + 72
                let peakY = midY + 38
                var lowerLeft = Path()
                lowerLeft.move(to: CGPoint(x: 16, y: lowerY))
                lowerLeft.addLine(to: CGPoint(x: midX - 196, y: lowerY))
                lowerLeft.addLine(to: CGPoint(x: midX - 164, y: peakY))
                lowerLeft.addLine(to: CGPoint(x: midX - 134, y: lowerY))
                lowerLeft.addLine(to: CGPoint(x: midX - 78, y: lowerY))

                var lowerRight = Path()
                lowerRight.move(to: CGPoint(x: midX + 78, y: lowerY))
                lowerRight.addLine(to: CGPoint(x: midX + 154, y: lowerY))
                lowerRight.addLine(to: CGPoint(x: midX + 184, y: peakY))
                lowerRight.addLine(to: CGPoint(x: midX + 214, y: lowerY))
                lowerRight.addLine(to: CGPoint(x: size.width - 16, y: lowerY))

                let traceStyle = StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                let traceColor = traceBlue.opacity(0.62)
                context.stroke(upperLeft, with: .color(traceColor), style: traceStyle)
                context.stroke(upperRight, with: .color(traceColor), style: traceStyle)
                context.stroke(lowerLeft, with: .color(traceColor), style: traceStyle)
                context.stroke(lowerRight, with: .color(traceColor), style: traceStyle)
            }

            // Center TensorBar squircle chip emblem
            tensorBarEmblem
                .scaleEffect(appeared ? 1.0 : 0.95)
        }
    }

    private var tensorBarEmblem: some View {
        ZStack {
            // Outer squircle
            RoundedRectangle(cornerRadius: 38, style: .continuous)
                .fill(cardFill)
                .frame(width: 160, height: 160)
                .overlay(
                    RoundedRectangle(cornerRadius: 38, style: .continuous)
                        .stroke(cardBorder.opacity(0.75), lineWidth: 1.5)
                )

            // 12 chip pins (3 per side)
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let innerHalf: CGFloat = 43
                let pinLength: CGFloat = 17
                let offsets: [CGFloat] = [-22, 0, 22]
                let style = StrokeStyle(lineWidth: 4.2, lineCap: .round)

                var pins = Path()
                for offset in offsets {
                    // Top pins
                    pins.move(to: CGPoint(x: center.x + offset, y: center.y - innerHalf))
                    pins.addLine(to: CGPoint(x: center.x + offset, y: center.y - innerHalf - pinLength))
                    // Bottom pins
                    pins.move(to: CGPoint(x: center.x + offset, y: center.y + innerHalf))
                    pins.addLine(to: CGPoint(x: center.x + offset, y: center.y + innerHalf + pinLength))
                    // Left pins
                    pins.move(to: CGPoint(x: center.x - innerHalf, y: center.y + offset))
                    pins.addLine(to: CGPoint(x: center.x - innerHalf - pinLength, y: center.y + offset))
                    // Right pins
                    pins.move(to: CGPoint(x: center.x + innerHalf, y: center.y + offset))
                    pins.addLine(to: CGPoint(x: center.x + innerHalf + pinLength, y: center.y + offset))
                }
                context.stroke(pins, with: .color(pinGray), style: style)
            }
            .frame(width: 160, height: 160)

            // Inner chip die
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .fill(bgColor)
                .frame(width: 82, height: 82)
                .overlay(
                    RoundedRectangle(cornerRadius: 19, style: .continuous)
                        .stroke(pinGray.opacity(0.9), lineWidth: 2.2)
                )

            // 4 vertical metric bars inside die
            HStack(alignment: .bottom, spacing: 5.5) {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(barGray)
                    .frame(width: 10, height: 22)

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(barGray)
                    .frame(width: 10, height: 36)

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(barGray)
                    .frame(width: 10, height: 28)

                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(accentBlue)
                    .frame(width: 10, height: 50)
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Page Copy

    private struct FeatureItem {
        let symbol: String
        let title: String
    }

    private var pageTitle: String {
        switch currentPage {
        case 0: return "Meet TensorBar."
        case 1: return "Zero-Agent SSH."
        default: return "Built for Focus."
        }
    }

    private var pageSubtitle: String {
        switch currentPage {
        case 0: return "Your compute, at a glance."
        case 1: return "Connect to your lab in seconds."
        default: return "Menu bar speed, workspace depth."
        }
    }

    private var pageDescription: String {
        switch currentPage {
        case 0:
            return "Monitor your GPUs, connect to your servers, and stay focused on your research."
        case 1:
            return "Uses your existing ~/.ssh/config and nvidia-smi — nothing to install on remote hosts."
        default:
            return "Check free GPUs from the menu bar, or open the workspace for live charts and telemetry."
        }
    }

    private var pageFeatures: [FeatureItem] {
        switch currentPage {
        case 0:
            return [
                FeatureItem(symbol: "server.rack", title: "Remote GPU Monitoring"),
                FeatureItem(symbol: "waveform.path.ecg.rectangle", title: "Real-time Compute Metrics"),
                FeatureItem(symbol: "bell", title: "Intelligent Notifications")
            ]
        case 1:
            return [
                FeatureItem(symbol: "terminal", title: "Native OpenSSH Integration"),
                FeatureItem(symbol: "doc.on.doc", title: "UUID-Safe CUDA Device Copy"),
                FeatureItem(symbol: "lock.shield", title: "Local-Only Credentials & Config")
            ]
        default:
            return [
                FeatureItem(symbol: "cpu", title: "Live Availability in Menu Bar"),
                FeatureItem(symbol: "chart.xyaxis.line", title: "Swift Charts Telemetry History"),
                FeatureItem(symbol: "macwindow", title: "Native Three-Column Workspace")
            ]
        }
    }

    private func finishWelcome() {
        onGetStarted()
    }
}
