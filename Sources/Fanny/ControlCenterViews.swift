import SwiftUI
import AppKit

// MARK: - macOS Control Center Frosted Glass Background

struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

// MARK: - Formatting Helpers

func formatTemperature(_ celsius: Double, fahrenheit: Bool) -> String {
    if fahrenheit {
        return "\(Int((celsius * 9.0 / 5.0 + 32.0).rounded())) °F"
    }
    return "\(Int(celsius.rounded())) °C"
}

func thermalColor(for celsius: Double) -> Color {
    if celsius >= 80 { return .red }
    if celsius >= 60 { return .orange }
    return .green
}

// MARK: - Menu Bar Control Center Popover

struct MenuBarControlCenterView: View {
    @ObservedObject var smc: SMCController
    var openMainWindow: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "fan.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Fanny Control Center")
                            .font(.system(size: 13, weight: .semibold))
                        Text(smc.modelIdentifier)
                            .font(.system(size: 10.5))
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
                Circle()
                    .fill(smc.hasControl ? Color.green : Color.orange)
                    .frame(width: 8, height: 8)
                Text(smc.hasControl ? "Full Control" : "Read-Only")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            // Quick Preset Tiles
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                presetTile(title: "Automatic", icon: "sparkles", active: smc.activePreset == "Automatic") {
                    smc.applyPreset("Automatic")
                }
                presetTile(title: "Silent (Min RPM)", icon: "speaker.slash.fill", active: smc.activePreset == "Silent (Min RPM)") {
                    smc.applyPreset("Silent (Min RPM)")
                }
                presetTile(title: "Balanced", icon: "gauge.medium", active: smc.activePreset == "Balanced") {
                    smc.applyPreset("Balanced")
                }
                presetTile(title: "Full Blast", icon: "wind", active: smc.activePreset == "Full Blast") {
                    smc.applyPreset("Full Blast")
                }
            }

            // Fan Cards
            VStack(spacing: 8) {
                ForEach(smc.fans) { fan in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(fan.name)
                                .font(.system(size: 12, weight: .medium))
                            Spacer()
                            Text("\(fan.currentRPM) RPM")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(.orange)
                        }

                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.1))
                                Capsule()
                                    .fill(fan.isCustom ? Color.accentColor : Color.orange)
                                    .frame(width: max(4, geo.size.width * fan.rpmFraction))
                            }
                        }
                        .frame(height: 5)

                        HStack(spacing: 6) {
                            quickModeButton("Auto", selected: fan.mode == .auto) {
                                smc.setFanMode(fanIndex: fan.id, mode: .auto)
                            }
                            quickModeButton("Min", selected: fan.mode == .constant && fan.targetRPM == fan.minRPM) {
                                smc.setFanMode(fanIndex: fan.id, mode: .constant, targetRPM: fan.minRPM)
                            }
                            quickModeButton("50%", selected: fan.mode == .constant && fan.targetRPM == (fan.minRPM + fan.maxRPM) / 2) {
                                smc.setFanMode(fanIndex: fan.id, mode: .constant, targetRPM: (fan.minRPM + fan.maxRPM) / 2)
                            }
                            quickModeButton("Max", selected: fan.mode == .constant && fan.targetRPM == fan.maxRPM) {
                                smc.setFanMode(fanIndex: fan.id, mode: .constant, targetRPM: fan.maxRPM)
                            }
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
                }
            }

            // Key Temperatures
            let topSensors = Array(smc.sensors.filter { $0.id == "TC0P" || $0.id == "TG0P" || $0.category == .ssd || $0.category == .battery }.prefix(4))
            if !topSensors.isEmpty {
                VStack(spacing: 5) {
                    ForEach(topSensors) { sensor in
                        HStack {
                            Circle()
                                .fill(thermalColor(for: sensor.celsius))
                                .frame(width: 6, height: 6)
                            Text(sensor.name)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(formatTemperature(sensor.celsius, fahrenheit: smc.useFahrenheit))
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                        }
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
            }

            if smc.isUnlocking {
                HStack(spacing: 6) {
                    ProgressView().scaleEffect(0.6)
                    Text("Unlocking Apple Silicon fan control (3–6s)...")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            } else if let msg = smc.statusMessage {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !smc.hasControl {
                Button(action: { smc.requestAdminPrivileges() }) {
                    HStack {
                        Image(systemName: "lock.shield")
                        Text("Enable Full Fan Control...")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Divider()

            HStack {
                Button("Open Control Center") {
                    openMainWindow()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Quit") {
                    smc.restoreAllFansToAutoSync()
                    NSApplication.shared.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .frame(width: 310)
        .background(VisualEffectBlur(material: .popover, blendingMode: .behindWindow))
    }

    private func presetTile(title: String, icon: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(active ? .white : .accentColor)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(active ? Color.white.opacity(0.2) : Color.accentColor.opacity(0.15)))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Spacer()
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(active ? Color.accentColor : Color.white.opacity(0.07))
            )
            .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }

    private func quickModeButton(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(selected ? Color.accentColor : Color.white.opacity(0.08))
                )
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Custom Fan Control Sheet

struct CustomFanSheet: View {
    @ObservedObject var smc: SMCController
    @ObservedObject var viewState: ViewState
    let fan: FanInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Image(systemName: "fan.fill")
                    .foregroundColor(.accentColor)
                Text("Custom Control — \(fan.name)")
                    .font(.headline)
                Spacer()
                Text("Current: \(fan.currentRPM) RPM")
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.secondary)
            }

            Picker("Control Mode", selection: $viewState.customMode) {
                Text("Constant RPM").tag(FanControlMode.constant)
                Text("Sensor-based").tag(FanControlMode.sensorBased)
            }
            .pickerStyle(.segmented)

            if viewState.customMode == .constant {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Target fan speed:")
                        Spacer()
                        Text("\(Int(viewState.sliderRPM)) RPM")
                            .font(.system(.title3, design: .monospaced))
                            .fontWeight(.bold)
                            .foregroundColor(.orange)
                    }

                    Slider(
                        value: $viewState.sliderRPM,
                        in: Double(fan.minRPM)...Double(max(fan.minRPM + 100, fan.maxRPM)),
                        step: 50
                    )

                    HStack(spacing: 8) {
                        Button("Min (\(fan.minRPM))") {
                            viewState.sliderRPM = Double(fan.minRPM)
                        }
                        Button("-100") {
                            viewState.sliderRPM = max(Double(fan.minRPM), viewState.sliderRPM - 100)
                        }
                        Spacer()
                        Button("50%") {
                            viewState.sliderRPM = Double((fan.minRPM + fan.maxRPM) / 2)
                        }
                        Spacer()
                        Button("+100") {
                            viewState.sliderRPM = min(Double(fan.maxRPM), viewState.sliderRPM + 100)
                        }
                        Button("Max (\(fan.maxRPM))") {
                            viewState.sliderRPM = Double(fan.maxRPM)
                        }
                    }
                    .controlSize(.small)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Linked sensor:", selection: $viewState.selectedSensorId) {
                        ForEach(smc.sensors) { sensor in
                            Text("\(sensor.name) (\(formatTemperature(sensor.celsius, fahrenheit: smc.useFahrenheit)))").tag(sensor.id)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Temperature to start increasing:")
                            Spacer()
                            Text("\(Int(viewState.minTemp)) °C")
                                .monospacedDigit()
                                .foregroundColor(.green)
                        }
                        Slider(value: $viewState.minTemp, in: 25...80, step: 1)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Maximum temperature (100% RPM):")
                            Spacer()
                            Text("\(Int(viewState.maxTemp)) °C")
                                .monospacedDigit()
                                .foregroundColor(.red)
                        }
                        Slider(value: $viewState.maxTemp, in: 45...105, step: 1)
                    }

                    Text("Fan stays at \(fan.minRPM) RPM below \(Int(viewState.minTemp)) °C and ramps smoothly to \(fan.maxRPM) RPM at \(Int(viewState.maxTemp)) °C.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))
            }

            if !smc.hasControl {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange)
                    Text("Administrator privileges are required to write fan speeds to AppleSMC.")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            }

            HStack {
                Button("Reset to Auto") {
                    smc.setFanMode(fanIndex: fan.id, mode: .auto)
                    viewState.editingFan = nil
                }
                Spacer()
                Button("Cancel") {
                    viewState.editingFan = nil
                }
                Button("Apply") {
                    smc.setFanMode(
                        fanIndex: fan.id,
                        mode: viewState.customMode,
                        targetRPM: Int(viewState.sliderRPM),
                        sensorId: viewState.selectedSensorId,
                        minTemp: viewState.minTemp,
                        maxTemp: viewState.maxTemp
                    )
                    viewState.editingFan = nil
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - Save Preset Sheet

struct SavePresetSheet: View {
    @ObservedObject var smc: SMCController
    @ObservedObject var viewState: ViewState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save Current Configuration as Preset")
                .font(.headline)
            TextField("Preset name (e.g., Quiet iMac HDD, Gaming)", text: $viewState.newPresetName)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel") {
                    viewState.showSavePreset = false
                }
                Button("Save") {
                    smc.saveCurrentAsPreset(name: viewState.newPresetName)
                    viewState.newPresetName = ""
                    viewState.showSavePreset = false
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewState.newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }
}

// MARK: - Preferences Sheet (with Autostart at Login)

struct PreferencesSheet: View {
    @ObservedObject var smc: SMCController
    @ObservedObject var viewState: ViewState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Preferences")
                .font(.headline)

            VStack(alignment: .leading, spacing: 10) {
                Text("System & Startup")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)

                Toggle("Autostart with system (Launch at Login)", isOn: Binding(
                    get: { smc.launchAtLogin },
                    set: { smc.toggleLaunchAtLogin($0) }
                ))
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))

            VStack(alignment: .leading, spacing: 10) {
                Text("Display & Polling")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)

                Toggle("Display temperatures in Fahrenheit (°F)", isOn: $smc.useFahrenheit)
                Toggle("Show fan RPM in menu bar", isOn: $smc.showMenuBarRPM)
                Toggle("Show CPU temperature in menu bar", isOn: $smc.showMenuBarTemp)

                Picker("Sensor refresh interval:", selection: $smc.refreshInterval) {
                    Text("1 second").tag(1.0)
                    Text("2 seconds").tag(2.0)
                    Text("5 seconds").tag(5.0)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.05)))

            HStack {
                Spacer()
                Button("Done") {
                    viewState.showPreferences = false
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 400)
    }
}

// MARK: - Help Sheet

struct HelpSheet: View {
    @ObservedObject var smc: SMCController
    @ObservedObject var viewState: ViewState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Fanny Control Center (\(smc.modelIdentifier))")
                .font(.headline)
            Text("• Works on both Intel & Apple Silicon Macs via IOKit (AppleSMC).")
            Text("• Use Constant RPM to quiet noisy fans (e.g., after an iMac HDD replacement) or boost cooling on a MacBook Pro.")
            Text("• Use Sensor-based mode to link any fan to a specific temperature sensor (CPU, GPU, Drive Bay/SSD).")
            Text("• Writing custom fan speeds requires root privileges. Click \"Enable Full Control...\" or launch with `sudo swift run`.")
            HStack {
                Spacer()
                Button("Close") {
                    viewState.showHelp = false
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 6)
        }
        .font(.system(size: 12.5))
        .padding(20)
        .frame(width: 440)
    }
}
