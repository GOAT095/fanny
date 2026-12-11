import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (() -> Void)?
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let currentPID = ProcessInfo.processInfo.processIdentifier
        if let bundleID = Bundle.main.bundleIdentifier {
            let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != currentPID }
            if let existing = others.first {
                existing.activate(options: [.activateAllWindows])
                NSApplication.shared.terminate(nil)
                return
            }
        }

        for sig in [SIGINT, SIGTERM, SIGHUP] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                self?.onWillTerminate?()
                NSApplication.shared.terminate(nil)
            }
            src.resume()
            signalSources.append(src)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }
}

@main
struct FannyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var smc = SMCController()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("Fanny Control Center (\(smc.modelIdentifier))", id: "main") {
            ContentView(smc: smc)
                .preferredColorScheme(.dark)
                .onAppear {
                    appDelegate.onWillTerminate = {
                        smc.restoreAllFansToAutoSync()
                    }
                }
        }
        .windowResizability(.contentSize)

        MenuBarExtra {
            MenuBarControlCenterView(smc: smc) {
                NSApplication.shared.activate(ignoringOtherApps: true)
                openWindow(id: "main")
            }
            .preferredColorScheme(.dark)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "fan.fill")
                if smc.showMenuBarRPM, let firstFan = smc.fans.first {
                    Text("\(firstFan.currentRPM)")
                        .monospacedDigit()
                }
                if smc.showMenuBarTemp, let cpu = smc.sensors.first(where: { $0.id == "TC0P" }) {
                    Text("· \(formatTemperature(cpu.celsius, fahrenheit: smc.useFahrenheit))")
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - View State (avoids @State macro for CommandLineTools compatibility)

final class ViewState: ObservableObject {
    @Published var editingFan: FanInfo?
    @Published var customMode: FanControlMode = .constant
    @Published var sliderRPM: Double = 2500
    @Published var selectedSensorId: String = "TC0P"
    @Published var minTemp: Double = 45
    @Published var maxTemp: Double = 85
    @Published var showPreferences: Bool = false
    @Published var showHelp: Bool = false
    @Published var showSavePreset: Bool = false
    @Published var newPresetName: String = ""
    @Published var sensorSearch: String = ""
}

// MARK: - Main Control Center Window

struct ContentView: View {
    @ObservedObject var smc: SMCController
    @StateObject private var viewState = ViewState()

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
            Divider().opacity(0.4)
            mainContentSplit
            Divider().opacity(0.4)
            bottomBar
        }
        .background(VisualEffectBlur(material: .underWindowBackground, blendingMode: .behindWindow))
        .frame(width: 900, height: 590)
        .sheet(item: $viewState.editingFan) { fan in
            CustomFanSheet(smc: smc, viewState: viewState, fan: fan)
        }
        .sheet(isPresented: $viewState.showSavePreset) {
            SavePresetSheet(smc: smc, viewState: viewState)
        }
        .sheet(isPresented: $viewState.showPreferences) {
            PreferencesSheet(smc: smc, viewState: viewState)
        }
        .sheet(isPresented: $viewState.showHelp) {
            HelpSheet(smc: smc, viewState: viewState)
        }
    }

    // MARK: Top Control Bar

    private var topControlBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.2))
                        .frame(width: 32, height: 32)
                    Image(systemName: "fan.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.accentColor)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Fanny Control Center")
                        .font(.system(size: 14, weight: .semibold))
                    Text("\(smc.modelIdentifier) · \(smc.fans.count) Fans")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Text("Active preset:")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)

                Picker("", selection: Binding(
                    get: { smc.activePreset },
                    set: { smc.applyPreset($0) }
                )) {
                    ForEach(smc.allPresets, id: \.self) { preset in
                        Text(preset).tag(preset)
                    }
                }
                .labelsHidden()
                .frame(width: 170)

                Menu {
                    Button("Save Current as Preset...") {
                        viewState.showSavePreset = true
                    }
                    if smc.customPresets.contains(where: { $0.name == smc.activePreset }) {
                        Button("Delete \"\(smc.activePreset)\"", role: .destructive) {
                            smc.deletePreset(name: smc.activePreset)
                        }
                    }
                    Divider()
                    Button("Refresh Sensors Now") {
                        smc.refresh()
                    }
                } label: {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28)
            }

            Spacer()

            if smc.hasControl {
                Label("Full Control", systemImage: "checkmark.shield.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.green.opacity(0.14)))
            } else {
                Button(action: { smc.requestAdminPrivileges() }) {
                    Label("Enable Full Control", systemImage: "lock.shield")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: Main Split View

    private var mainContentSplit: some View {
        HStack(spacing: 0) {
            fansControlPane
            Divider().opacity(0.4)
            sensorsPane
        }
    }

    // MARK: Left Pane — Modern Fan Control Cards

    private var fansControlPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Fans")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    quickPresetChip("Auto", active: smc.activePreset == "Automatic") {
                        smc.applyPreset("Automatic")
                    }
                    quickPresetChip("Silent", active: smc.activePreset == "Silent (Min RPM)") {
                        smc.applyPreset("Silent (Min RPM)")
                    }
                    quickPresetChip("Full Blast", active: smc.activePreset == "Full Blast") {
                        smc.applyPreset("Full Blast")
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            ScrollView {
                VStack(spacing: 12) {
                    ForEach(smc.fans) { fan in
                        fanCard(fan)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
            }
        }
        .frame(width: 550)
    }

    private func fanCard(_ fan: FanInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                // Circular RPM Gauge
                ZStack {
                    Circle()
                        .stroke(Color.white.opacity(0.1), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: fan.rpmFraction)
                        .stroke(
                            fan.isCustom ? Color.accentColor : Color.orange,
                            style: StrokeStyle(lineWidth: 5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "fan.fill")
                        .font(.system(size: 16))
                        .foregroundColor(fan.currentRPM > 0 ? .white : .gray)
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(fan.name)
                            .font(.system(size: 14, weight: .semibold))
                        Text(fan.mode.rawValue)
                            .font(.system(size: 10.5, weight: .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(fan.isCustom ? Color.accentColor.opacity(0.25) : Color.white.opacity(0.1)))
                            .foregroundColor(fan.isCustom ? .accentColor : .secondary)
                    }

                    HStack(spacing: 4) {
                        Text("\(fan.minRPM)")
                            .foregroundColor(.secondary)
                        Text("—")
                            .foregroundColor(.secondary.opacity(0.6))
                        Text("\(fan.currentRPM) RPM")
                            .foregroundColor(.orange)
                            .fontWeight(.bold)
                        Text("—")
                            .foregroundColor(.secondary.opacity(0.6))
                        Text("\(fan.maxRPM)")
                            .foregroundColor(.secondary)
                    }
                    .font(.system(size: 12, design: .monospaced))
                }

                Spacer()

                // Auto / Custom... Segmented Pill
                HStack(spacing: 1) {
                    Button(action: {
                        smc.setFanMode(fanIndex: fan.id, mode: .auto)
                    }) {
                        Text("Auto")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 64, height: 26)
                            .background(fan.isCustom ? Color.white.opacity(0.08) : Color.white.opacity(0.26))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        viewState.customMode = fan.mode == .sensorBased ? .sensorBased : .constant
                        viewState.sliderRPM = Double(max(fan.minRPM, fan.targetRPM))
                        viewState.selectedSensorId = fan.sensorId
                        viewState.minTemp = fan.minTemp
                        viewState.maxTemp = fan.maxTemp
                        viewState.editingFan = fan
                    }) {
                        Text("Custom...")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 80, height: 26)
                            .background(fan.isCustom ? Color.accentColor : Color.white.opacity(0.08))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                }
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.18), lineWidth: 0.8))
            }

            // Inline Quick Slider for Constant RPM or Sensor Info
            if fan.mode == .sensorBased {
                let sName = smc.sensors.first(where: { $0.id == fan.sensorId })?.name ?? fan.sensorId
                HStack(spacing: 6) {
                    Image(systemName: "thermometer.medium")
                        .foregroundColor(.accentColor)
                    Text("Linked to \(sName): \(Int(fan.minTemp))°C → \(Int(fan.maxTemp))°C (Target: \(fan.targetRPM) RPM)")
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .padding(.top, 2)
            } else {
                HStack(spacing: 8) {
                    Text("Custom RPM:")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Slider(
                        value: Binding(
                            get: { Double(fan.isCustom ? fan.targetRPM : max(fan.minRPM, fan.currentRPM)) },
                            set: { newVal in
                                let rounded = Int(newVal)
                                if rounded != fan.targetRPM || !fan.isCustom {
                                    smc.setFanMode(fanIndex: fan.id, mode: .constant, targetRPM: rounded)
                                }
                            }
                        ),
                        in: Double(fan.minRPM)...Double(max(fan.minRPM + 100, fan.maxRPM)),
                        step: 50
                    )
                    Button("-100") {
                        let base = fan.isCustom ? fan.targetRPM : max(fan.minRPM, fan.currentRPM)
                        smc.setFanMode(fanIndex: fan.id, mode: .constant, targetRPM: max(fan.minRPM, base - 100))
                    }
                    .controlSize(.mini)
                    TextField(
                        "RPM",
                        value: Binding(
                            get: { fan.isCustom ? fan.targetRPM : max(fan.minRPM, fan.currentRPM) },
                            set: { newRPM in
                                smc.setFanMode(fanIndex: fan.id, mode: .constant, targetRPM: newRPM)
                            }
                        ),
                        format: .number.grouping(.never)
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(width: 58)
                    Button("+100") {
                        let base = fan.isCustom ? fan.targetRPM : max(fan.minRPM, fan.currentRPM)
                        smc.setFanMode(fanIndex: fan.id, mode: .constant, targetRPM: min(fan.maxRPM, base + 100))
                    }
                    .controlSize(.mini)
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func quickPresetChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(active ? Color.accentColor : Color.white.opacity(0.08)))
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }

    // MARK: Right Pane — Temperature Sensors

    private var sensorsPane: some View {
        let query = viewState.sensorSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty
            ? smc.sensors
            : smc.sensors.filter { $0.name.lowercased().contains(query) || $0.id.lowercased().contains(query) }
        let nonDriveSensors = filtered.filter { $0.category != .ssd }
        let driveSensors = filtered.filter { $0.category == .ssd }

        return VStack(spacing: 0) {
            HStack {
                Text("Temperature Sensors")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Text(smc.useFahrenheit ? "°F" : "°C")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 8)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("Filter sensors...", text: $viewState.sensorSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.06)))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider().opacity(0.3)

            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(Array(nonDriveSensors.enumerated()), id: \.element.id) { idx, sensor in
                        sensorRow(sensor, index: idx)
                    }

                    if !driveSensors.isEmpty {
                        HStack {
                            Text("Disk Drives:")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .padding(.bottom, 3)

                        ForEach(Array(driveSensors.enumerated()), id: \.element.id) { idx, sensor in
                            sensorRow(sensor, index: idx)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func sensorRow(_ sensor: TempSensor, index: Int) -> some View {
        HStack(spacing: 8) {
            sensorIcon(for: sensor.category)
                .frame(width: 16, alignment: .center)
            Text(sensor.name)
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer()
            Circle()
                .fill(thermalColor(for: sensor.celsius))
                .frame(width: 6, height: 6)
            Text(formatTemperature(sensor.celsius, fahrenheit: smc.useFahrenheit))
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
        .padding(.horizontal, 12)
        .frame(height: 24)
        .background(index.isMultiple(of: 2) ? Color.white.opacity(0.025) : Color.clear)
    }

    @ViewBuilder
    private func sensorIcon(for category: SensorCategory) -> some View {
        switch category {
        case .battery:
            Image(systemName: "battery.100").font(.system(size: 11)).foregroundColor(.green)
        case .cpu:
            Image(systemName: "cpu").font(.system(size: 11)).foregroundColor(.green)
        case .gpu:
            Image(systemName: "memorychip").font(.system(size: 11)).foregroundColor(.green)
        case .power:
            Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundColor(.yellow)
        case .trackpad:
            Image(systemName: "rectangle.and.hand.point.up.left").font(.system(size: 10)).foregroundColor(.secondary)
        case .ambient:
            Image(systemName: "wind").font(.system(size: 10)).foregroundColor(.cyan)
        case .ssd:
            Image(systemName: "internaldrive").font(.system(size: 11)).foregroundColor(.green)
        }
    }

    // MARK: Bottom Bar

    private var bottomBar: some View {
        HStack(spacing: 12) {
            if let msg = smc.statusMessage {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundColor(.orange)
                    Text(msg)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                        .lineLimit(1)
                }
            } else if let cpu = smc.sensors.first(where: { $0.id == "TC0P" }),
                      let maxSensor = smc.sensors.max(by: { $0.celsius < $1.celsius }) {
                Text("CPU: \(formatTemperature(cpu.celsius, fahrenheit: smc.useFahrenheit))  ·  Peak: \(maxSensor.name) (\(formatTemperature(maxSensor.celsius, fahrenheit: smc.useFahrenheit)))")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Button("Hide to menu bar") {
                NSApplication.shared.keyWindow?.close()
            }
            .controlSize(.regular)

            Button("Preferences...") {
                viewState.showPreferences = true
            }
            .controlSize(.regular)

            Button(action: { viewState.showHelp = true }) {
                Image(systemName: "questionmark.circle")
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
