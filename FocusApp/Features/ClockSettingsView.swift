import SwiftUI

struct ClockSettingsView: View {
    @ObservedObject var clock: ClockController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var height
    @State var page: Page = .display

    enum Page: String, CaseIterable {
        case display = "Display", date = "Date", chime = "Chime"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if height == .compact {
                    HStack(spacing: 0) {
                        preview.frame(maxWidth: 260)
                        settings
                    }
                } else {
                    preview
                    settings
                }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Clock settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private var preview: some View {
        LiveClock(clock: clock)
            .frame(height: height == .compact ? 150 : 162)
            .clockCard()
            .padding(.horizontal)
            .padding(.vertical, 10)
    }

    private var settings: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            Form {
                switch page {
                case .display: displaySettings
                case .date: dateSettings
                case .chime: chimeSettings
                }
            }
            .toggleStyle(SwitchToggleStyle(tint: .green))
            .environment(\.editMode, .constant(page == .date ? .active : .inactive))
            .id(page)
            .contentMargins(.top, 12, for: .scrollContent)
        }
    }

    @ViewBuilder private var displaySettings: some View {
        Section {
            Picker("Style", selection: $clock.preferences.style) {
                ForEach(ClockPreferences.Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("Layout", selection: $clock.preferences.layout) {
                ForEach(ClockPreferences.Layout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Toggle("24-hour time", isOn: $clock.preferences.twentyFourHour)
            Toggle("Show seconds", isOn: $clock.preferences.seconds)
        }
        Section("Numbers") {
            Picker("Font", selection: $clock.preferences.typeface) {
                ForEach(ClockPreferences.Typeface.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            slider("Size", value: $clock.preferences.scale, range: 0.5...1, step: 0.01)
            slider("Spacing", value: $clock.preferences.spacing, range: 0...0.24, step: 0.01)
        }
        Section("Colors") {
            ColorPicker("Text", selection: color($clock.preferences.ink), supportsOpacity: false)
            ColorPicker("Background", selection: color($clock.preferences.background), supportsOpacity: false)
            Button("Reset colors") {
                clock.preferences.ink = ClockPreferences().ink
                clock.preferences.background = ClockPreferences().background
            }
        }
    }

    private func color(_ binding: Binding<ClockColor>) -> Binding<Color> {
        Binding(get: { binding.wrappedValue.color }, set: { binding.wrappedValue = ClockColor($0) })
    }

    @ViewBuilder private var dateSettings: some View {
        Section {
            Picker("Format", selection: $clock.preferences.date.format) {
                ForEach(ClockDate.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        Section {
            ForEach(clock.preferences.date.order, id: \.self) { field in
                Toggle(field.rawValue, isOn: Binding(
                    get: { clock.preferences.date.visible.contains(field) },
                    set: { show in
                        if show { clock.preferences.date.visible.insert(field) }
                        else { clock.preferences.date.visible.remove(field) }
                    }
                ))
            }
            .onMove { indices, destination in
                clock.preferences.date.order.move(fromOffsets: indices, toOffset: destination)
            }
        } footer: {
            Text("Drag to reorder. Turn off all four to hide the date.")
        }
    }

    @ViewBuilder private var chimeSettings: some View {
        Section {
            Toggle("Hourly chime", isOn: $clock.preferences.chime.enabled)
            if clock.preferences.chime.enabled {
                Toggle("Also at half past", isOn: $clock.preferences.chime.halfHour)
            }
        }
        if clock.preferences.chime.enabled {
            Section {
                Picker("Sound", selection: $clock.preferences.chime.tone) {
                    ForEach(ClockChime.Tone.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                slider("Volume", value: $clock.preferences.chime.volume, range: 0...1, step: 0.05)
                Button { clock.play() } label: { Label("Test sound", systemImage: "speaker.wave.2") }
                    .disabled(clock.preferences.chime.volume == 0)
            }
            Section {
                Toggle("Play outside Clock", isOn: $clock.preferences.chime.outsideClock)
            } footer: {
                Text("When LockIn is in the background, chimes use notifications. Focus, Silent Mode and device volume can limit sound.")
            }
            if let error = clock.chimeError {
                Section {
                    Text(error)
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Link("Open Settings", destination: url)
                    }
                }
            }
        }
    }

    private func slider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(label)
                Spacer()
                Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
                .accessibilityLabel(label)
        }
    }
}
