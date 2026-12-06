import Foundation
import IOKit
import AppKit

// MARK: - Data Models

enum FanControlMode: String, Codable, Equatable {
    case auto = "Auto"
    case constant = "Constant"
    case sensorBased = "Sensor"
}

struct FanInfo: Identifiable, Equatable {
    let id: Int
    let name: String
    var minRPM: Int
    var currentRPM: Int
    var maxRPM: Int
    var mode: FanControlMode = .auto
    var targetRPM: Int = 2000
    var sensorId: String = "TC0P"
    var minTemp: Double = 45
    var maxTemp: Double = 85

    var isCustom: Bool { mode != .auto }

    var rpmFraction: Double {
        guard maxRPM > 0 else { return 0 }
        return min(1.0, max(0.0, Double(currentRPM) / Double(maxRPM)))
    }
}

enum SensorCategory: String, CaseIterable {
    case cpu = "CPU"
    case gpu = "GPU"
    case battery = "Battery"
    case power = "Power"
    case ssd = "Disk Drives"
    case trackpad = "Enclosure"
    case ambient = "Ambient"
}

struct TempSensor: Identifiable, Equatable {
    let id: String
    let name: String
    let celsius: Double
    let category: SensorCategory
}

struct FanPresetRule: Codable, Equatable {
    var fanIndex: Int
    var mode: FanControlMode
    var targetRPM: Int
    var sensorId: String
    var minTemp: Double
    var maxTemp: Double
}

struct FanPreset: Identifiable, Codable, Equatable {
    var id: String { name }
    let name: String
    let isBuiltIn: Bool
    var rules: [FanPresetRule]
}

// MARK: - Launch at Login (LaunchAgent)

enum LaunchAtLoginManager {
    private static let label = "com.fanny.controlcenter"

    private static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) -> String? {
        if enabled {
            guard let execPath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first else {
                return "Could not determine executable path for autostart."
            }
            let dir = plistURL.deletingLastPathComponent()
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let plist: [String: Any] = [
                    "Label": label,
                    "ProgramArguments": [execPath],
                    "RunAtLoad": true,
                    "KeepAlive": false
                ]
                let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                try data.write(to: plistURL, options: .atomic)
                return nil
            } catch {
                return "Failed to enable autostart: \(error.localizedDescription)"
            }
        } else {
            do {
                if FileManager.default.fileExists(atPath: plistURL.path) {
                    try FileManager.default.removeItem(at: plistURL)
                }
                return nil
            } catch {
                return "Failed to disable autostart: \(error.localizedDescription)"
            }
        }
    }
}

// MARK: - AppleSMC 80-byte C-layout buffer

private struct SMCKeyInfo {
    var dataSize: UInt32
    var dataType: UInt32
    var dataAttributes: UInt8
}

private enum SMCSelector: UInt32 {
    case handleYPCEvent = 2
}

private enum SMCCommand: UInt8 {
    case readKey = 5
    case writeKey = 6
    case getKeyInfo = 9
}

private struct SMCValue {
    var dataSize: UInt32
    var dataType: String
    var bytes: [UInt8]
}

// MARK: - SMC Controller

final class SMCController: ObservableObject {
    @Published var fans: [FanInfo] = [
        FanInfo(id: 0, name: "Left side", minRPM: 1350, currentRPM: 0, maxRPM: 5349),
        FanInfo(id: 1, name: "Right side", minRPM: 1458, currentRPM: 0, maxRPM: 5777)
    ]
    @Published var sensors: [TempSensor] = []
    @Published var activePreset: String = "Automatic"
    @Published var customPresets: [FanPreset] = []
    @Published var isRoot: Bool = (geteuid() == 0)
    @Published var hasControl: Bool = SMCController.checkHasControl()
    @Published var isUnlocking: Bool = false
    @Published var statusMessage: String?
    @Published var modelIdentifier: String = SMCController.readModelIdentifier()
    @Published var useFahrenheit: Bool = false {
        didSet { UserDefaults.standard.set(useFahrenheit, forKey: "Fanny.useFahrenheit") }
    }
    @Published var showMenuBarRPM: Bool = true {
        didSet { UserDefaults.standard.set(showMenuBarRPM, forKey: "Fanny.showMenuBarRPM") }
    }
    @Published var showMenuBarTemp: Bool = true {
        didSet { UserDefaults.standard.set(showMenuBarTemp, forKey: "Fanny.showMenuBarTemp") }
    }
    @Published var refreshInterval: Double = 2.0 {
        didSet {
            UserDefaults.standard.set(refreshInterval, forKey: "Fanny.refreshInterval")
            restartPolling()
        }
    }
    @Published var launchAtLogin: Bool = LaunchAtLoginManager.isEnabled

    private var connection: io_connect_t = 0
    private var timer: Timer?
    private var keyInfoCache: [UInt32: SMCKeyInfo] = [:]
    private let smcWriteQueue = DispatchQueue(label: "com.fanny.smcwrite")
    private var refreshTickCount: Int = 0
    private let presetsDefaultsKey = "Fanny.customPresets"

    static let builtInPresetNames = ["Automatic", "Silent (Min RPM)", "Balanced", "Full Blast"]

    var allPresets: [String] {
        Self.builtInPresetNames + customPresets.map(\.name) + ["Custom"]
    }

    // Covers both Apple Silicon (M1/M2/M3/M4) and Intel Macs (MacBook Pro, iMac, Mac mini)
    private let sensorDefinitions: [(key: String, name: String, category: SensorCategory)] = [
        ("TB0T", "Battery", .battery),
        ("TB1T", "Battery Gas Gauge", .battery),
        ("TB2T", "Battery Sensor 2", .battery),
        ("TC0P", "CPU Core Average", .cpu),
        ("TC0D", "CPU Die (Intel)", .cpu),
        ("TC0E", "CPU Core Package", .cpu),
        ("TC0F", "CPU Core PECI", .cpu),
        ("Tp01", "CPU Efficiency Core 1", .cpu),
        ("Tp02", "CPU Efficiency Core 2", .cpu),
        ("Tp03", "CPU Efficiency Core 3", .cpu),
        ("Tp04", "CPU Efficiency Core 4", .cpu),
        ("Tp05", "CPU Efficiency Core 5", .cpu),
        ("Tp06", "CPU Efficiency Core 6", .cpu),
        ("Tp07", "CPU Efficiency Core 7", .cpu),
        ("Tp08", "CPU Efficiency Core 8", .cpu),
        ("Tp09", "CPU Efficiency Core 9", .cpu),
        ("Tp0A", "CPU Efficiency Core 10", .cpu),
        ("Tp0B", "CPU Efficiency Core 11", .cpu),
        ("Tp0C", "CPU Efficiency Core 12", .cpu),
        ("Tp0D", "CPU Efficiency Core 13", .cpu),
        ("Tp0E", "CPU Efficiency Core 14", .cpu),
        ("Tp0F", "CPU Efficiency Core 15", .cpu),
        ("Tp0H", "CPU Efficiency Core 16", .cpu),
        ("Tp0L", "CPU Efficiency Core 17", .cpu),
        ("Te05", "CPU Efficiency Core E1", .cpu),
        ("Te09", "CPU Efficiency Core E2", .cpu),
        ("Te0D", "CPU Efficiency Core E3", .cpu),
        ("Te0H", "CPU Efficiency Core E4", .cpu),
        ("Te0L", "CPU Efficiency Core E5", .cpu),
        ("Te0P", "CPU Efficiency Core E6", .cpu),
        ("Te0S", "CPU Efficiency Core E7", .cpu),
        ("Te0T", "CPU Efficiency Core E8", .cpu),
        ("Tp0P", "CPU Performance Core 1", .cpu),
        ("Tp0T", "CPU Performance Core 2", .cpu),
        ("Tp0X", "CPU Performance Core 3", .cpu),
        ("Tp0b", "CPU Performance Core 4", .cpu),
        ("Tp0d", "CPU Performance Core 5", .cpu),
        ("Tp0f", "CPU Performance Core 6", .cpu),
        ("Tp0h", "CPU Performance Core 7", .cpu),
        ("Tp0j", "CPU Performance Core 8", .cpu),
        ("Tp0l", "CPU Performance Core 9", .cpu),
        ("Tp0n", "CPU Performance Core 10", .cpu),
        ("Tp0p", "CPU Performance Core 11", .cpu),
        ("TG0P", "GPU Clusters Average", .gpu),
        ("TG0D", "GPU Die (Intel)", .gpu),
        ("Tg04", "GPU Cluster 1", .gpu),
        ("Tg05", "GPU Cluster 2", .gpu),
        ("Tg08", "GPU Cluster 3", .gpu),
        ("Tg09", "GPU Cluster 4", .gpu),
        ("Tg0D", "GPU Cluster 5", .gpu),
        ("Tg0H", "GPU Cluster 6", .gpu),
        ("Tg0L", "GPU Cluster 7", .gpu),
        ("Tg0P", "GPU Cluster 8", .gpu),
        ("Tg0f", "GPU Cluster 9", .gpu),
        ("Tg0j", "GPU Cluster 10", .gpu),
        ("Tg0n", "GPU Cluster 11", .gpu),
        ("Tg0r", "GPU Cluster 12", .gpu),
        ("Tg0v", "GPU Cluster 13", .gpu),
        ("Tg0z", "GPU Cluster 14", .gpu),
        ("PM0P", "Power Manager Die", .power),
        ("TP0P", "Power Supply Proximity", .power),
        ("TA0P", "Ambient Air", .ambient),
        ("Ts0P", "Trackpad", .trackpad),
        ("Ts1P", "Trackpad Actuator", .trackpad),
        ("TH0A", "APPLE SSD AP0512Z", .ssd),
        ("TH0B", "APPLE SSD Controller", .ssd),
        ("TH0P", "Drive Bay / HDD", .ssd),
        ("TH0O", "Optical / Secondary Drive", .ssd)
    ]

    private var discoveredSensorDefs: [(key: String, name: String, category: SensorCategory)] = []

    init() {
        loadPreferences()
        openSMC()
        discoverFans()
        discoverTemperatureSensors()
        startPolling()
    }

    deinit {
        timer?.invalidate()
        if connection != 0 {
            IOServiceClose(connection)
        }
    }

    private func loadPreferences() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "Fanny.useFahrenheit") != nil {
            useFahrenheit = defaults.bool(forKey: "Fanny.useFahrenheit")
        }
        if defaults.object(forKey: "Fanny.showMenuBarRPM") != nil {
            showMenuBarRPM = defaults.bool(forKey: "Fanny.showMenuBarRPM")
        }
        if defaults.object(forKey: "Fanny.showMenuBarTemp") != nil {
            showMenuBarTemp = defaults.bool(forKey: "Fanny.showMenuBarTemp")
        }
        let savedInterval = defaults.double(forKey: "Fanny.refreshInterval")
        if savedInterval > 0 {
            refreshInterval = savedInterval
        }
        if let data = defaults.data(forKey: presetsDefaultsKey),
           let decoded = try? JSONDecoder().decode([FanPreset].self, from: data) {
            customPresets = decoded
        }
    }

    func toggleLaunchAtLogin(_ enabled: Bool) {
        if let err = LaunchAtLoginManager.setEnabled(enabled) {
            statusMessage = err
            launchAtLogin = LaunchAtLoginManager.isEnabled
        } else {
            launchAtLogin = enabled
            statusMessage = nil
        }
    }

    static func readModelIdentifier() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "Mac" }
        var model = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(cString: model)
    }

    private func openSMC() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            statusMessage = "AppleSMC service not found"
            return
        }
        let result = IOServiceOpen(service, mach_task_self_, 0, &connection)
        IOObjectRelease(service)
        if result != kIOReturnSuccess {
            statusMessage = "Failed to open AppleSMC (code \(result))"
        }
    }

    func startPolling() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func restartPolling() {
        startPolling()
    }

    private func discoverFans() {
        guard connection != 0 else { return }
        if let fNumVal = readKey("FNum"), let count = decodeInt(fNumVal), count > 0, count <= 6 {
            var discovered: [FanInfo] = []
            for i in 0..<count {
                let defaultName: String
                if count == 1 {
                    defaultName = "System Fan"
                } else if count == 2 {
                    defaultName = i == 0 ? "Left side" : "Right side"
                } else {
                    defaultName = "Fan \(i + 1)"
                }

                let minVal = readKey("F\(i)Mn").flatMap(decodeFloat) ?? (i == 0 ? 1350 : 1458)
                let maxVal = readKey("F\(i)Mx").flatMap(decodeFloat) ?? (i == 0 ? 5349 : 5777)
                let curVal = readKey("F\(i)Ac").flatMap(decodeFloat) ?? 0
                let modeVal = readKey("F\(i)Md").flatMap(decodeInt) ?? 0
                let tgVal = readKey("F\(i)Tg").flatMap(decodeFloat) ?? minVal

                discovered.append(FanInfo(
                    id: i,
                    name: defaultName,
                    minRPM: Int(minVal.rounded()),
                    currentRPM: Int(curVal.rounded()),
                    maxRPM: Int(maxVal.rounded()),
                    mode: modeVal == 1 ? .constant : .auto,
                    targetRPM: Int(tgVal.rounded())
                ))
            }
            if !discovered.isEmpty {
                DispatchQueue.main.async {
                    self.fans = discovered
                }
            }
        }
    }

    private func sensorDefinition(forKey key: String) -> (key: String, name: String, category: SensorCategory) {
        if let known = sensorDefinitions.first(where: { $0.key == key }) {
            return known
        }
        if key.hasPrefix("Tp") { return (key, "CPU Core (\(key))", .cpu) }
        if key.hasPrefix("Te") { return (key, "CPU Efficiency (\(key))", .cpu) }
        if key.hasPrefix("TC") || key.hasPrefix("Tc") { return (key, "CPU (\(key))", .cpu) }
        if key.hasPrefix("Tg") || key.hasPrefix("TG") { return (key, "GPU Cluster (\(key))", .gpu) }
        if key.hasPrefix("TB") { return (key, "Battery (\(key))", .battery) }
        if key.hasPrefix("TH") { return (key, "Drive / SSD (\(key))", .ssd) }
        if key.hasPrefix("Ts") { return (key, "Enclosure (\(key))", .trackpad) }
        if key.hasPrefix("TA") { return (key, "Ambient (\(key))", .ambient) }
        if key.hasPrefix("TP") || key.hasPrefix("PM") { return (key, "Power (\(key))", .power) }
        return (key, "Thermal (\(key))", .cpu)
    }

    private func discoverTemperatureSensors() {
        guard connection != 0 else {
            discoveredSensorDefs = sensorDefinitions
            return
        }
        var found: [(key: String, name: String, category: SensorCategory)] = []
        var seen = Set<String>()
        if let keyCountVal = readKey("#KEY"), let total = decodeInt(keyCountVal), total > 0, total <= 10000 {
            for idx in 0..<UInt32(total) {
                guard let key = getKeyAtIndex(idx), (key.hasPrefix("T") || key == "PM0P"), !seen.contains(key) else { continue }
                if let val = readKey(key), let temp = decodeFloat(val), temp > 5.0, temp < 125.0 {
                    seen.insert(key)
                    found.append(sensorDefinition(forKey: key))
                }
            }
        }
        discoveredSensorDefs = found.isEmpty ? sensorDefinitions : found
    }

    func refresh() {
        refreshTickCount += 1
        var updatedFans = fans
        var liveSensors: [TempSensor] = []

        if connection != 0 {
            for i in 0..<updatedFans.count {
                if let rpm = readKey("F\(i)Ac").flatMap(decodeFloat) {
                    updatedFans[i].currentRPM = max(0, Int(rpm.rounded()))
                }
                if let minRpm = readKey("F\(i)Mn").flatMap(decodeFloat), minRpm > 0 {
                    updatedFans[i].minRPM = Int(minRpm.rounded())
                }
                if let maxRpm = readKey("F\(i)Mx").flatMap(decodeFloat), maxRpm > 0 {
                    updatedFans[i].maxRPM = Int(maxRpm.rounded())
                }
            }
            let defsToRead = discoveredSensorDefs.isEmpty ? sensorDefinitions : discoveredSensorDefs
            for def in defsToRead {
                if let val = readKey(def.key), let temp = decodeFloat(val), temp > 5.0, temp < 125.0 {
                    liveSensors.append(TempSensor(id: def.key, name: def.name, celsius: temp, category: def.category))
                }
            }
        } else if Self.checkHasControl() {
            readStatusFromHelper(fans: &updatedFans, sensors: &liveSensors)
        }

        if !liveSensors.contains(where: { $0.id == "TC0P" }) {
            let cpuTemps = liveSensors.filter { $0.category == .cpu }.map(\.celsius)
            if !cpuTemps.isEmpty {
                let avg = cpuTemps.reduce(0, +) / Double(cpuTemps.count)
                liveSensors.insert(TempSensor(id: "TC0P", name: "CPU Core Average", celsius: avg, category: .cpu), at: 0)
            }
        }
        if !liveSensors.contains(where: { $0.id == "TG0P" }) {
            let gpuTemps = liveSensors.filter { $0.category == .gpu }.map(\.celsius)
            if !gpuTemps.isEmpty {
                let avg = gpuTemps.reduce(0, +) / Double(gpuTemps.count)
                liveSensors.append(TempSensor(id: "TG0P", name: "GPU Clusters Average", celsius: avg, category: .gpu))
            }
        }

        if liveSensors.isEmpty {
            liveSensors = [
                TempSensor(id: "TB1T", name: "Battery Gas Gauge", celsius: 28, category: .battery),
                TempSensor(id: "TC0P", name: "CPU Core Average", celsius: 44, category: .cpu),
                TempSensor(id: "TG0P", name: "GPU Clusters Average", celsius: 43, category: .gpu),
                TempSensor(id: "PM0P", name: "Power Manager Die", celsius: 40, category: .power),
                TempSensor(id: "TP0P", name: "Power Supply Proximity", celsius: 34, category: .power),
                TempSensor(id: "Ts0P", name: "Trackpad", celsius: 28, category: .trackpad),
                TempSensor(id: "TH0A", name: "APPLE SSD AP0512Z", celsius: 27, category: .ssd)
            ]
        }

        for i in 0..<updatedFans.count where updatedFans[i].mode == .sensorBased {
            let sensorTemp = liveSensors.first(where: { $0.id == updatedFans[i].sensorId })?.celsius ?? 45
            let fan = updatedFans[i]
            let ratio: Double
            if sensorTemp <= fan.minTemp {
                ratio = 0
            } else if sensorTemp >= fan.maxTemp {
                ratio = 1
            } else {
                ratio = (sensorTemp - fan.minTemp) / max(1, fan.maxTemp - fan.minTemp)
            }
            let target = Int(Double(fan.minRPM) + ratio * Double(fan.maxRPM - fan.minRPM))
            updatedFans[i].targetRPM = target
            if hasControl && !isUnlocking {
                _ = writeFanSpeed(fanIndex: i, manual: true, rpm: target)
            }
        }

        if hasControl && !isUnlocking && refreshTickCount.isMultiple(of: 5) {
            for i in 0..<updatedFans.count where updatedFans[i].mode == .constant {
                _ = writeFanSpeed(fanIndex: i, manual: true, rpm: updatedFans[i].targetRPM)
            }
        }

        DispatchQueue.main.async {
            self.fans = updatedFans
            self.sensors = liveSensors
        }
    }

    private func readStatusFromHelper(fans updatedFans: inout [FanInfo], sensors liveSensors: inout [TempSensor]) {
        let process = Process()
        process.executableURL = Self.helperURL
        process.arguments = ["status"]
        let outPipe = Pipe()
        process.standardOutput = outPipe
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
            if let fanList = json["fans"] as? [[String: Any]] {
                for item in fanList {
                    guard let id = item["id"] as? Int, id < updatedFans.count else { continue }
                    if let cur = item["current"] as? Int { updatedFans[id].currentRPM = max(0, cur) }
                    if let mn = item["min"] as? Int, mn > 0 { updatedFans[id].minRPM = mn }
                    if let mx = item["max"] as? Int, mx > 0 { updatedFans[id].maxRPM = mx }
                }
            }
            if let temps = json["temps"] as? [String: Double] {
                for key in temps.keys.sorted() {
                    if let v = temps[key] {
                        let def = sensorDefinition(forKey: key)
                        liveSensors.append(TempSensor(id: def.key, name: def.name, celsius: v, category: def.category))
                    }
                }
            }
        } catch {
            // Ignore transient helper read error
        }
    }

    // MARK: - Presets & Fan Control

    func applyPreset(_ presetName: String) {
        activePreset = presetName
        switch presetName {
        case "Automatic":
            for i in 0..<fans.count {
                setFanMode(fanIndex: i, mode: .auto, updatePreset: false)
            }
        case "Silent (Min RPM)":
            for i in 0..<fans.count {
                setFanMode(fanIndex: i, mode: .constant, targetRPM: fans[i].minRPM, updatePreset: false)
            }
        case "Balanced":
            for i in 0..<fans.count {
                let mid = (fans[i].minRPM + fans[i].maxRPM) / 2
                setFanMode(fanIndex: i, mode: .sensorBased, targetRPM: mid, sensorId: "TC0P", minTemp: 50, maxTemp: 88, updatePreset: false)
            }
        case "Full Blast":
            for i in 0..<fans.count {
                setFanMode(fanIndex: i, mode: .constant, targetRPM: fans[i].maxRPM, updatePreset: false)
            }
        default:
            if let preset = customPresets.first(where: { $0.name == presetName }) {
                for rule in preset.rules where rule.fanIndex < fans.count {
                    setFanMode(
                        fanIndex: rule.fanIndex,
                        mode: rule.mode,
                        targetRPM: rule.targetRPM,
                        sensorId: rule.sensorId,
                        minTemp: rule.minTemp,
                        maxTemp: rule.maxTemp,
                        updatePreset: false
                    )
                }
            }
        }
    }

    func saveCurrentAsPreset(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !Self.builtInPresetNames.contains(trimmed), trimmed != "Custom" else { return }
        let rules = fans.map {
            FanPresetRule(
                fanIndex: $0.id,
                mode: $0.mode,
                targetRPM: $0.targetRPM,
                sensorId: $0.sensorId,
                minTemp: $0.minTemp,
                maxTemp: $0.maxTemp
            )
        }
        customPresets.removeAll { $0.name == trimmed }
        customPresets.append(FanPreset(name: trimmed, isBuiltIn: false, rules: rules))
        persistPresets()
        activePreset = trimmed
    }

    func deletePreset(name: String) {
        customPresets.removeAll { $0.name == name }
        persistPresets()
        if activePreset == name {
            activePreset = "Custom"
        }
    }

    private func persistPresets() {
        if let data = try? JSONEncoder().encode(customPresets) {
            UserDefaults.standard.set(data, forKey: presetsDefaultsKey)
        }
    }

    func setFanMode(
        fanIndex: Int,
        mode: FanControlMode,
        targetRPM: Int? = nil,
        sensorId: String? = nil,
        minTemp: Double? = nil,
        maxTemp: Double? = nil,
        updatePreset: Bool = true
    ) {
        guard fanIndex < fans.count else { return }
        fans[fanIndex].mode = mode
        if let rpm = targetRPM {
            fans[fanIndex].targetRPM = min(max(rpm, fans[fanIndex].minRPM), fans[fanIndex].maxRPM)
        }
        if let sId = sensorId {
            fans[fanIndex].sensorId = sId
        }
        if let minT = minTemp {
            fans[fanIndex].minTemp = minT
        }
        if let maxT = maxTemp {
            fans[fanIndex].maxTemp = max(fans[fanIndex].minTemp + 5, maxT)
        }

        if updatePreset {
            if fans.allSatisfy({ $0.mode == .auto }) {
                activePreset = "Automatic"
            } else if fans.allSatisfy({ $0.mode == .constant && $0.targetRPM == $0.maxRPM }) {
                activePreset = "Full Blast"
            } else if fans.allSatisfy({ $0.mode == .constant && $0.targetRPM == $0.minRPM }) {
                activePreset = "Silent (Min RPM)"
            } else {
                activePreset = "Custom"
            }
        }

        let isManual = (mode != .auto)
        let rpmToWrite = fans[fanIndex].targetRPM
        let success = writeFanSpeed(fanIndex: fanIndex, manual: isManual, rpm: rpmToWrite)
        if !success && !hasControl {
            statusMessage = "Click 'Enable Full Control' in the top bar to control fans."
        } else if success {
            statusMessage = nil
        }
    }

    private static var helperURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Fanny/fanny-smc")
    }

    static func checkHasControl() -> Bool {
        if geteuid() == 0 { return true }
        let path = helperURL.path
        guard FileManager.default.isExecutableFile(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let owner = attrs[.ownerAccountID] as? NSNumber,
              let perms = attrs[.posixPermissions] as? NSNumber else {
            return false
        }
        return owner.intValue == 0 && (perms.intValue & 0o4000) != 0
    }

    func requestAdminPrivileges() {
        let execPath = Bundle.main.executablePath ?? ProcessInfo.processInfo.arguments.first ?? ""
        let execDir = URL(fileURLWithPath: execPath).deletingLastPathComponent().path
        let candidatePaths = [
            URL(fileURLWithPath: execDir).appendingPathComponent("fanny-smc").path,
            FileManager.default.currentDirectoryPath + "/.build/debug/fanny-smc",
            FileManager.default.currentDirectoryPath + "/.build/release/fanny-smc"
        ]
        guard let sourceHelper = candidatePaths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            statusMessage = "Helper 'fanny-smc' not found. Run: swift build"
            return
        }

        let destURL = Self.helperURL
        do {
            try FileManager.default.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(atPath: sourceHelper, toPath: destURL.path)
        } catch {
            statusMessage = "Failed to prepare helper: \(error.localizedDescription)"
            return
        }

        let escaped = destURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let script = "do shell script \"chown root:wheel '\(escaped)' && chmod 4755 '\(escaped)'\" with administrator privileges"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 && Self.checkHasControl() {
                hasControl = true
                statusMessage = nil
                for fan in fans where fan.isCustom {
                    _ = writeFanSpeed(fanIndex: fan.id, manual: true, rpm: fan.targetRPM)
                }
            } else {
                statusMessage = "Administrator authorization cancelled."
            }
        } catch {
            statusMessage = "Failed to authorize helper: \(error.localizedDescription)"
        }
    }

    // MARK: - Low-Level SMC Read / Write (Intel + Apple Silicon)

    func restoreAllFansToAutoSync() {
        guard hasControl else { return }
        for i in 0..<fans.count {
            fans[i].mode = .auto
            if isRoot && connection != 0 {
                _ = writeKey("F\(i)Md", uint8Value: 0) || writeKey("F\(i)md", uint8Value: 0)
                if let fsVal = readKey("FS! "), let currentMask = decodeInt(fsVal) {
                    _ = writeKey("FS! ", uint16Value: UInt16(currentMask & ~(1 << i)))
                }
            } else if FileManager.default.isExecutableFile(atPath: Self.helperURL.path) {
                let pid = "\(ProcessInfo.processInfo.processIdentifier)"
                let process = Process()
                process.executableURL = Self.helperURL
                process.arguments = ["set", "\(i)", "auto", i == fans.count - 1 ? "1" : "0", pid]
                try? process.run()
                process.waitUntilExit()
            }
        }
        if isRoot && connection != 0 {
            _ = writeKey("Ftst", uint8Value: 0)
        }
        activePreset = "Automatic"
    }

    @discardableResult
    private func writeFanSpeed(fanIndex: Int, manual: Bool, rpm: Int) -> Bool {
        let allAuto = fans.allSatisfy { $0.mode == .auto }
        guard hasControl else { return false }

        smcWriteQueue.async { [weak self] in
            guard let self = self else { return }

            if self.isRoot && self.connection != 0 {
                if manual {
                    var modeOk = self.writeKey("F\(fanIndex)Md", uint8Value: 1) || self.writeKey("F\(fanIndex)md", uint8Value: 1)
                    if !modeOk {
                        DispatchQueue.main.async {
                            self.isUnlocking = true
                            self.statusMessage = "Unlocking fan control (may take 3–6s on M3/M4)..."
                        }
                        if self.writeKey("Ftst", uint8Value: 1) {
                            for _ in 0..<60 {
                                usleep(100_000)
                                if self.writeKey("F\(fanIndex)Md", uint8Value: 1) || self.writeKey("F\(fanIndex)md", uint8Value: 1) {
                                    modeOk = true
                                    break
                                }
                            }
                        }
                    }
                    if !modeOk, let fsVal = self.readKey("FS! "), let currentMask = self.decodeInt(fsVal) {
                        let bit = 1 << fanIndex
                        modeOk = self.writeKey("FS! ", uint16Value: UInt16(currentMask | bit))
                    }
                    let tgOk = modeOk && self.writeKey("F\(fanIndex)Tg", floatOrFpe2Value: Float(rpm))
                    DispatchQueue.main.async {
                        self.isUnlocking = false
                        self.statusMessage = tgOk ? nil : "SMC rejected fan \(fanIndex) manual mode."
                    }
                } else {
                    _ = self.writeKey("F\(fanIndex)Md", uint8Value: 0) || self.writeKey("F\(fanIndex)md", uint8Value: 0)
                    if let fsVal = self.readKey("FS! "), let currentMask = self.decodeInt(fsVal) {
                        _ = self.writeKey("FS! ", uint16Value: UInt16(currentMask & ~(1 << fanIndex)))
                    }
                    if allAuto {
                        _ = self.writeKey("Ftst", uint8Value: 0)
                    }
                    DispatchQueue.main.async {
                        self.isUnlocking = false
                        self.statusMessage = nil
                    }
                }
                return
            }

            guard Self.checkHasControl() else { return }
            DispatchQueue.main.async {
                if manual {
                    self.isUnlocking = true
                }
            }
            let pid = "\(ProcessInfo.processInfo.processIdentifier)"
            let process = Process()
            process.executableURL = Self.helperURL
            if manual {
                process.arguments = ["set", "\(fanIndex)", "manual", "\(rpm)", pid]
            } else {
                process.arguments = ["set", "\(fanIndex)", "auto", allAuto ? "1" : "0", pid]
            }
            let errPipe = Pipe()
            process.standardError = errPipe
            do {
                try process.run()
                process.waitUntilExit()
                let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                DispatchQueue.main.async {
                    self.isUnlocking = false
                    if process.terminationStatus != 0 {
                        self.statusMessage = "SMC write failed: \(errText.trimmingCharacters(in: .whitespacesAndNewlines))"
                    } else {
                        self.statusMessage = nil
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isUnlocking = false
                    self.statusMessage = "Helper error: \(error.localizedDescription)"
                }
            }
        }
        return true
    }

    private func fourCC(_ key: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in key.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    private func typeString(_ code: UInt32) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xff),
            UInt8((code >> 16) & 0xff),
            UInt8((code >> 8) & 0xff),
            UInt8(code & 0xff)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? ""
    }

    private func writeUInt32(_ buf: inout [UInt8], offset: Int, value: UInt32) {
        var v = value
        withUnsafeBytes(of: &v) { ptr in
            for i in 0..<4 { buf[offset + i] = ptr[i] }
        }
    }

    private func readUInt32(_ buf: [UInt8], offset: Int) -> UInt32 {
        var v: UInt32 = 0
        withUnsafeMutableBytes(of: &v) { ptr in
            for i in 0..<4 { ptr[i] = buf[offset + i] }
        }
        return v
    }

    private func callSMC(input: [UInt8], output: inout [UInt8]) -> kern_return_t {
        var outputSize = 80
        return input.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                IOConnectCallStructMethod(
                    connection,
                    SMCSelector.handleYPCEvent.rawValue,
                    inPtr.baseAddress!,
                    80,
                    outPtr.baseAddress!,
                    &outputSize
                )
            }
        }
    }

    private func getKeyAtIndex(_ index: UInt32) -> String? {
        guard connection != 0 else { return nil }
        var input = [UInt8](repeating: 0, count: 80)
        var output = [UInt8](repeating: 0, count: 80)
        input[42] = 8 // kSMCGetKeyFromIndex
        writeUInt32(&input, offset: 44, value: index)
        let kr = callSMC(input: input, output: &output)
        guard kr == kIOReturnSuccess, output[40] == 0 else { return nil }
        return typeString(readUInt32(output, offset: 0))
    }

    private func getKeyInfo(_ keyCode: UInt32) -> SMCKeyInfo? {
        if let cached = keyInfoCache[keyCode] {
            return cached
        }
        var input = [UInt8](repeating: 0, count: 80)
        var output = [UInt8](repeating: 0, count: 80)
        writeUInt32(&input, offset: 0, value: keyCode)
        input[42] = SMCCommand.getKeyInfo.rawValue

        let kr = callSMC(input: input, output: &output)
        let dataSize = readUInt32(output, offset: 28)
        let dataType = readUInt32(output, offset: 32)
        guard kr == kIOReturnSuccess, output[40] == 0, dataSize > 0 else {
            return nil
        }
        let info = SMCKeyInfo(dataSize: dataSize, dataType: dataType, dataAttributes: output[36])
        keyInfoCache[keyCode] = info
        return info
    }

    private func readKey(_ key: String) -> SMCValue? {
        guard connection != 0 else { return nil }
        let keyCode = fourCC(key)
        guard let info = getKeyInfo(keyCode) else { return nil }

        var input = [UInt8](repeating: 0, count: 80)
        var output = [UInt8](repeating: 0, count: 80)
        writeUInt32(&input, offset: 0, value: keyCode)
        writeUInt32(&input, offset: 28, value: info.dataSize)
        input[42] = SMCCommand.readKey.rawValue

        let kr = callSMC(input: input, output: &output)
        guard kr == kIOReturnSuccess, output[40] == 0 else { return nil }

        let rawBytes = Array(output[48..<(48 + min(32, Int(info.dataSize)))])
        return SMCValue(dataSize: info.dataSize, dataType: typeString(info.dataType), bytes: rawBytes)
    }

    private func writeKey(_ key: String, uint8Value: UInt8) -> Bool {
        let keyCode = fourCC(key)
        guard let info = getKeyInfo(keyCode) else { return false }

        var input = [UInt8](repeating: 0, count: 80)
        var output = [UInt8](repeating: 0, count: 80)
        writeUInt32(&input, offset: 0, value: keyCode)
        writeUInt32(&input, offset: 28, value: info.dataSize)
        input[42] = SMCCommand.writeKey.rawValue
        input[48] = uint8Value

        let kr = callSMC(input: input, output: &output)
        return kr == kIOReturnSuccess && output[40] == 0
    }

    private func writeKey(_ key: String, uint16Value: UInt16) -> Bool {
        let keyCode = fourCC(key)
        guard let info = getKeyInfo(keyCode), info.dataSize >= 2 else { return false }

        var input = [UInt8](repeating: 0, count: 80)
        var output = [UInt8](repeating: 0, count: 80)
        writeUInt32(&input, offset: 0, value: keyCode)
        writeUInt32(&input, offset: 28, value: info.dataSize)
        input[42] = SMCCommand.writeKey.rawValue
        input[48] = UInt8((uint16Value >> 8) & 0xff)
        input[49] = UInt8(uint16Value & 0xff)

        let kr = callSMC(input: input, output: &output)
        return kr == kIOReturnSuccess && output[40] == 0
    }

    private func writeKey(_ key: String, floatOrFpe2Value value: Float) -> Bool {
        let keyCode = fourCC(key)
        guard let info = getKeyInfo(keyCode) else { return false }
        let type = typeString(info.dataType)

        var input = [UInt8](repeating: 0, count: 80)
        var output = [UInt8](repeating: 0, count: 80)
        writeUInt32(&input, offset: 0, value: keyCode)
        writeUInt32(&input, offset: 28, value: info.dataSize)
        input[42] = SMCCommand.writeKey.rawValue

        if type == "flt " && info.dataSize == 4 {
            var floatVal = value
            withUnsafeBytes(of: &floatVal) { ptr in
                for i in 0..<4 { input[48 + i] = ptr[i] }
            }
        } else if type == "fpe2" && info.dataSize == 2 {
            let encoded = UInt16(max(0, min(16383, value)) * 4.0)
            input[48] = UInt8((encoded >> 8) & 0xff)
            input[49] = UInt8(encoded & 0xff)
        } else {
            return false
        }

        let kr = callSMC(input: input, output: &output)
        return kr == kIOReturnSuccess && output[40] == 0
    }

    // MARK: - Decoders

    private func decodeFloat(_ value: SMCValue) -> Double? {
        let b = value.bytes
        switch value.dataType {
        case "flt ":
            guard b.count >= 4 else { return nil }
            var f: Float = 0
            withUnsafeMutableBytes(of: &f) { ptr in
                ptr[0] = b[0]
                ptr[1] = b[1]
                ptr[2] = b[2]
                ptr[3] = b[3]
            }
            return Double(f)
        case "fpe2":
            guard b.count >= 2 else { return nil }
            let raw = (UInt16(b[0]) << 8) | UInt16(b[1])
            return Double(raw) / 4.0
        case "sp78":
            guard b.count >= 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(b[0]) << 8) | UInt16(b[1]))
            return Double(raw) / 256.0
        default:
            return nil
        }
    }

    private func decodeInt(_ value: SMCValue) -> Int? {
        let b = value.bytes
        switch value.dataType {
        case "ui8 ":
            return b.first.map(Int.init)
        case "ui16":
            guard b.count >= 2 else { return nil }
            return Int((UInt16(b[0]) << 8) | UInt16(b[1]))
        case "ui32":
            guard b.count >= 4 else { return nil }
            return Int((UInt32(b[0]) << 24) | (UInt32(b[1]) << 16) | (UInt32(b[2]) << 8) | UInt32(b[3]))
        default:
            return nil
        }
    }
}
