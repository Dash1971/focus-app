import SwiftUI

extension ClockColor {
    var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

    init(_ color: Color) {
        let rgb = color.resolve(in: EnvironmentValues())
        self.init(Double(rgb.red), Double(rgb.green), Double(rgb.blue))
    }
}

private extension ClockPreferences.Typeface {
    var design: Font.Design {
        switch self {
        case .system: .default
        case .rounded: .rounded
        case .mono: .monospaced
        case .serif: .serif
        }
    }
}

struct ClockPanel: View {
    @ObservedObject var clock: ClockController
    @State private var settings = false
    @State private var fullscreen = false
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        VStack(spacing: 18) {
            LiveClock(clock: clock)
                .containerRelativeFrame(.vertical) { length, _ in min(460, max(220, length - 196)) }
                .clockCard()
                .onTapGesture { fullscreen = true }
            let layout = textSize >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12))
                                              : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Button { settings = true } label: {
                    actionLabel("Customize", icon: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                Button { fullscreen = true } label: {
                    actionLabel("Full screen", icon: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderedProminent)
                .tint(.white)
                .foregroundStyle(.black)
            }
            .controlSize(.large)
        }
        .sheet(isPresented: $settings) { ClockSettingsView(clock: clock) }
        .fullScreenCover(isPresented: $fullscreen) { DeskClock(clock: clock) }
    }

    private func actionLabel(_ title: String, icon: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: icon).fixedSize()
            Text(title).lineLimit(1).minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }
}

extension View {
    func clockCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        return clipShape(shape).overlay(shape.stroke(.white.opacity(0.14)))
    }
}

struct DeskClock: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @ObservedObject var clock: ClockController
    @State private var controls = true
    @State private var settings = false
    @State private var previousIdle: Bool?

    var body: some View {
        LiveClock(clock: clock)
            .background(clock.preferences.background.color.ignoresSafeArea())
            .contentShape(Rectangle())
            .onTapGesture { controls.toggle() }
            .accessibilityAction(named: "Show controls") { controls = true }
            .accessibilityAction(.escape) { dismiss() }
            .overlay(alignment: .top) {
                if controls || UIAccessibility.isVoiceOverRunning {
                    HStack {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Exit full screen")
                        Spacer()
                        Button { settings = true } label: {
                            Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Clock settings")
                    }
                    .foregroundStyle(.white)
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.top, 4)
                    .background(LinearGradient(colors: [.black.opacity(0.65), .clear],
                                               startPoint: .top, endPoint: .bottom))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: controls)
            .task(id: controls) {
                guard controls else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { controls = false }
            }
            .statusBarHidden()
            .persistentSystemOverlays(.hidden)
            .sheet(isPresented: $settings) { ClockSettingsView(clock: clock) }
            .onChange(of: phase, initial: true) { _, phase in
                if phase == .active {
                    if previousIdle == nil { previousIdle = UIApplication.shared.isIdleTimerDisabled }
                    UIApplication.shared.isIdleTimerDisabled = true
                } else {
                    restoreIdle()
                }
            }
            .onDisappear { restoreIdle() }
    }

    private func restoreIdle() {
        if let previousIdle { UIApplication.shared.isIdleTimerDisabled = previousIdle }
        previousIdle = nil
    }
}

struct LiveClock: View {
    @ObservedObject var clock: ClockController

    var body: some View {
        TimelineView(.periodic(from: Date(timeIntervalSince1970: 0), by: 1)) { context in
            ClockFace(preferences: clock.preferences, instant: context.date)
        }
        .onAppear { clock.faceAppeared() }
        .onDisappear { clock.faceDisappeared() }
    }
}

struct ClockFace: View {
    let preferences: ClockPreferences
    let instant: Date

    var body: some View {
        let reading = preferences.reading(at: instant)
        GeometryReader { proxy in
            let size = proxy.size
            let stacked = preferences.layout == .stacked ||
                (preferences.layout == .adaptive && size.height > size.width * 1.15)
            let flip = preferences.style == .flip
            let count = CGFloat(reading.groups.count)
            let glyphWidth = flip ? 0.76 : 0.67
            let pairWidth = 2 * glyphWidth + preferences.spacing
            let colonWidth = 0.26 + preferences.spacing
            let unitsWide = stacked ? pairWidth : pairWidth * count + (count - 1) * colonWidth
            let unitsHigh = stacked ? count * 1.23 - 0.08 : 1.15
            let caption = min(30, max(11, min(size.width * 0.049, size.height * 0.105)))
            let footer = !reading.date.isEmpty || reading.period != nil
            let available = size.height * 0.88 - (footer ? caption * 1.95 : 0)
            let point = max(1, min(size.width * 0.94 / unitsWide, available / unitsHigh) * preferences.scale)
            let axis = stacked ? AnyLayout(VStackLayout(spacing: point * 0.08))
                               : AnyLayout(HStackLayout(spacing: 0))
            VStack(spacing: caption * 0.6) {
                axis {
                    ForEach(reading.groups.indices, id: \.self) { index in
                        if index > 0 && !stacked {
                            VStack(spacing: point * 0.24) {
                                ForEach(0..<2) { _ in
                                    Circle().frame(width: point * 0.085, height: point * 0.085)
                                }
                            }
                            .frame(width: point * colonWidth)
                            .opacity(flip ? 0.6 : 1)
                        }
                        HStack(spacing: point * preferences.spacing) {
                            ForEach(0..<2) { offset in
                                let digit = String(Array(reading.groups[index])[offset])
                                if flip {
                                    FlipDigit(digit: digit, point: point, background: preferences.background.color)
                                } else {
                                    Text(digit).frame(width: point * glyphWidth, height: point * 1.15)
                                }
                            }
                        }
                    }
                }
                .font(.system(size: point, weight: preferences.style == .minimal ? .light : .bold,
                              design: preferences.typeface.design).monospacedDigit())
                .lineLimit(1)
                if footer {
                    HStack(spacing: caption * 0.65) {
                        if let period = reading.period {
                            Text(period).fontWeight(.bold).tracking(1)
                        }
                        if reading.period != nil && !reading.date.isEmpty {
                            Circle().frame(width: 3, height: 3).opacity(0.5)
                        }
                        if !reading.date.isEmpty {
                            Text(reading.date).opacity(0.78)
                        }
                    }
                    .font(.system(size: caption, weight: .medium, design: preferences.typeface.design))
                    .lineLimit(1)
                    .minimumScaleFactor(0.45)
                    .frame(maxWidth: size.width * 0.9)
                }
            }
            .foregroundStyle(preferences.ink.color)
            .frame(width: size.width, height: size.height)
        }
        .background(preferences.background.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([reading.spokenTime, reading.date].filter { !$0.isEmpty }.joined(separator: ", "))
    }
}

private struct FlipDigit: View {
    let digit: String
    let point: CGFloat
    let background: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var outgoing: String?

    var body: some View {
        Color.clear
            .frame(width: point * 0.76, height: point * 1.12)
            .keyframeAnimator(initialValue: 1.0, trigger: digit) { [outgoing, reduceMotion] base, progress in
                base.overlay {
                    if let outgoing, progress < 1, !reduceMotion {
                        ZStack {
                            half(digit, upper: true).offset(y: -point * 0.28)
                            half(outgoing, upper: false).offset(y: point * 0.28)
                            if progress < 0.5 {
                                half(outgoing, upper: true)
                                    .brightness(-0.35 * progress)
                                    .rotation3DEffect(.degrees(-180 * progress), axis: (1, 0, 0),
                                                      anchor: .bottom, perspective: 0.4)
                                    .offset(y: -point * 0.28)
                            } else {
                                half(digit, upper: false)
                                    .brightness(-0.35 * (1 - progress))
                                    .rotation3DEffect(.degrees(180 * (1 - progress)), axis: (1, 0, 0),
                                                      anchor: .top, perspective: 0.4)
                                    .offset(y: point * 0.28)
                            }
                        }
                    } else {
                        tile(digit)
                    }
                }
            } keyframes: { _ in
                MoveKeyframe(0.0)
                LinearKeyframe(0.5, duration: 0.19, timingCurve: .easeIn)
                LinearKeyframe(1.0, duration: 0.19, timingCurve: .easeOut)
            }
            .overlay(Rectangle().fill(.black.opacity(0.5)).frame(height: max(1, point * 0.014)))
            .onChange(of: digit) { old, _ in outgoing = old }
    }

    nonisolated private func tile(_ value: String) -> some View {
        Text(value)
            .frame(width: point * 0.76, height: point * 1.12)
            .background(.foreground.opacity(0.115))
            .background(LinearGradient(colors: [.white.opacity(0.08), .black.opacity(0.08)],
                                       startPoint: .top, endPoint: .bottom))
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: point * 0.09))
    }

    nonisolated private func half(_ value: String, upper: Bool) -> some View {
        tile(value)
            .frame(height: point * 0.56, alignment: upper ? .top : .bottom)
            .clipped()
    }
}
