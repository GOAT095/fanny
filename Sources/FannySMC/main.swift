import Foundation
import IOKit

// Exact 80-byte C-layout buffer for AppleSMC SMCKeyData_t:
//   0..3:   key (UInt32)
//   4..27:  vers + pLimitData
//   28..31: keyInfo.dataSize (UInt32)
//   32..35: keyInfo.dataType (UInt32)
//   36:     keyInfo.dataAttributes (UInt8)
//   40:     result (UInt8)
//   41:     status (UInt8)
//   42:     data8 (UInt8)
//   44..47: data32 (UInt32)
//   48..79: bytes[32]

private struct SMCKeyInfo {
    var dataSize: UInt32
    var dataType: UInt32
    var dataAttributes: UInt8
}

private func fourCC(_ key: String) -> UInt32 {
    key.utf8.prefix(4).reduce(0) { ($0 << 8) | UInt32($1) }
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

private func callSMC(_ conn: io_connect_t, input: [UInt8], output: inout [UInt8]) -> kern_return_t {
    var outSize = 80
    return input.withUnsafeBytes { inPtr in
        output.withUnsafeMutableBytes { outPtr in
            IOConnectCallStructMethod(conn, 2, inPtr.baseAddress!, 80, outPtr.baseAddress!, &outSize)
        }
    }
}

private func getKeyInfo(_ conn: io_connect_t, key: String) -> SMCKeyInfo? {
    var input = [UInt8](repeating: 0, count: 80)
    var output = [UInt8](repeating: 0, count: 80)
    writeUInt32(&input, offset: 0, value: fourCC(key))
    input[42] = 9 // kSMCGetKeyInfo
    let kr = callSMC(conn, input: input, output: &output)
    let dataSize = readUInt32(output, offset: 28)
    let dataType = readUInt32(output, offset: 32)
    let result = output[40]
    guard kr == kIOReturnSuccess, result == 0, dataSize > 0 else { return nil }
    return SMCKeyInfo(dataSize: dataSize, dataType: dataType, dataAttributes: output[36])
}

private func readKey(_ conn: io_connect_t, key: String) -> (String, [UInt8])? {
    guard let info = getKeyInfo(conn, key: key) else { return nil }
    var input = [UInt8](repeating: 0, count: 80)
    var output = [UInt8](repeating: 0, count: 80)
    writeUInt32(&input, offset: 0, value: fourCC(key))
    writeUInt32(&input, offset: 28, value: info.dataSize)
    input[42] = 5 // kSMCReadKey
    let kr = callSMC(conn, input: input, output: &output)
    guard kr == kIOReturnSuccess, output[40] == 0 else { return nil }
    let bytes = Array(output[48..<(48 + min(32, Int(info.dataSize)))])
    return (typeString(info.dataType), bytes)
}

private func decodeFloat(_ type: String, _ b: [UInt8]) -> Double? {
    switch type {
    case "flt ":
        guard b.count >= 4 else { return nil }
        var f: Float = 0
        withUnsafeMutableBytes(of: &f) { ptr in
            ptr[0] = b[0]; ptr[1] = b[1]; ptr[2] = b[2]; ptr[3] = b[3]
        }
        return Double(f)
    case "fpe2":
        guard b.count >= 2 else { return nil }
        return Double((UInt16(b[0]) << 8) | UInt16(b[1])) / 4.0
    case "sp78":
        guard b.count >= 2 else { return nil }
        return Double(Int16(bitPattern: (UInt16(b[0]) << 8) | UInt16(b[1]))) / 256.0
    default:
        return nil
    }
}

private func decodeInt(_ type: String, _ b: [UInt8]) -> Int? {
    switch type {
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

private func getKeyAtIndex(_ conn: io_connect_t, index: UInt32) -> String? {
    var input = [UInt8](repeating: 0, count: 80)
    var output = [UInt8](repeating: 0, count: 80)
    input[42] = 8 // kSMCGetKeyFromIndex
    writeUInt32(&input, offset: 44, value: index)
    let kr = callSMC(conn, input: input, output: &output)
    guard kr == kIOReturnSuccess, output[40] == 0 else { return nil }
    return typeString(readUInt32(output, offset: 0))
}

private func writeUInt8(_ conn: io_connect_t, key: String, value: UInt8) -> (kern_return_t, UInt8) {
    guard let info = getKeyInfo(conn, key: key) else { return (kIOReturnNotFound, 0) }
    var input = [UInt8](repeating: 0, count: 80)
    var output = [UInt8](repeating: 0, count: 80)
    writeUInt32(&input, offset: 0, value: fourCC(key))
    writeUInt32(&input, offset: 28, value: info.dataSize)
    input[42] = 6 // kSMCWriteKey
    input[48] = value
    let kr = callSMC(conn, input: input, output: &output)
    return (kr, output[40])
}

private func writeUInt16(_ conn: io_connect_t, key: String, value: UInt16) -> Bool {
    guard let info = getKeyInfo(conn, key: key), info.dataSize >= 2 else { return false }
    var input = [UInt8](repeating: 0, count: 80)
    var output = [UInt8](repeating: 0, count: 80)
    writeUInt32(&input, offset: 0, value: fourCC(key))
    writeUInt32(&input, offset: 28, value: info.dataSize)
    input[42] = 6
    input[48] = UInt8((value >> 8) & 0xff)
    input[49] = UInt8(value & 0xff)
    let kr = callSMC(conn, input: input, output: &output)
    return kr == kIOReturnSuccess && output[40] == 0
}

private func writeFloatOrFpe2(_ conn: io_connect_t, key: String, value: Float) -> (kern_return_t, UInt8) {
    guard let info = getKeyInfo(conn, key: key) else { return (kIOReturnNotFound, 0) }
    let type = typeString(info.dataType)
    var input = [UInt8](repeating: 0, count: 80)
    var output = [UInt8](repeating: 0, count: 80)
    writeUInt32(&input, offset: 0, value: fourCC(key))
    writeUInt32(&input, offset: 28, value: info.dataSize)
    input[42] = 6

    if type == "flt " && info.dataSize == 4 {
        var f = value
        withUnsafeBytes(of: &f) { ptr in
            for i in 0..<4 { input[48 + i] = ptr[i] }
        }
    } else if type == "fpe2" && info.dataSize == 2 {
        let encoded = UInt16(max(0, min(16383, value)) * 4.0)
        input[48] = UInt8((encoded >> 8) & 0xff)
        input[49] = UInt8(encoded & 0xff)
    } else {
        return (kIOReturnUnsupported, 0)
    }

    let kr = callSMC(conn, input: input, output: &output)
    return (kr, output[40])
}

private func resolveModeKey(_ conn: io_connect_t, fanIndex: Int) -> String? {
    let upper = "F\(fanIndex)Md"
    if getKeyInfo(conn, key: upper) != nil { return upper }
    let lower = "F\(fanIndex)md"
    if getKeyInfo(conn, key: lower) != nil { return lower }
    return nil
}

private func trySetManualMode(_ conn: io_connect_t, fanIndex: Int) -> (Bool, String) {
    if let modeKey = resolveModeKey(conn, fanIndex: fanIndex) {
        let (kr, res) = writeUInt8(conn, key: modeKey, value: 1)
        if kr == kIOReturnSuccess && res == 0 {
            return (true, "")
        }
        let (tstKr, tstRes) = writeUInt8(conn, key: "Ftst", value: 1)
        if tstKr == kIOReturnSuccess && tstRes == 0 {
            for _ in 0..<60 {
                usleep(100_000)
                let (retryKr, retryRes) = writeUInt8(conn, key: modeKey, value: 1)
                if retryKr == kIOReturnSuccess && retryRes == 0 {
                    return (true, "")
                }
            }
            return (false, "\(modeKey) still rejected after Ftst=1 (kr=\(kr), res=\(res))")
        }
        return (false, "\(modeKey) rejected (kr=\(kr), res=\(res)) and Ftst failed (kr=\(tstKr), res=\(tstRes))")
    } else if let (t, b) = readKey(conn, key: "FS! "), let mask = decodeInt(t, b) {
        let newMask = UInt16(mask) | UInt16(1 << fanIndex)
        let ok = writeUInt16(conn, key: "FS! ", value: newMask)
        return (ok, ok ? "" : "FS! write failed")
    }
    return (false, "No F\(fanIndex)Md/F\(fanIndex)md/FS! key found")
}

setuid(0)

let args = CommandLine.arguments
guard args.count >= 2 else {
    fputs("Usage: fanny-smc <set|status> ...\n", stderr)
    exit(2)
}

let svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
guard svc != 0 else {
    fputs("AppleSMC service not found\n", stderr)
    exit(1)
}

var conn: io_connect_t = 0
let openKr = IOServiceOpen(svc, mach_task_self_, 0, &conn)
IOObjectRelease(svc)
guard openKr == kIOReturnSuccess, conn != 0 else {
    fputs("IOServiceOpen failed: \(openKr) (euid=\(geteuid()))\n", stderr)
    exit(1)
}
defer { IOServiceClose(conn) }

if args[1] == "status" {
    var fanList: [[String: Int]] = []
    let count: Int
    if let (t, b) = readKey(conn, key: "FNum"), let c = decodeInt(t, b), c > 0, c <= 6 {
        count = c
    } else {
        count = 2
    }
    for i in 0..<count {
        let cur = readKey(conn, key: "F\(i)Ac").flatMap { decodeFloat($0.0, $0.1) } ?? 0
        let mn = readKey(conn, key: "F\(i)Mn").flatMap { decodeFloat($0.0, $0.1) } ?? 0
        let mx = readKey(conn, key: "F\(i)Mx").flatMap { decodeFloat($0.0, $0.1) } ?? 0
        fanList.append([
            "id": i,
            "current": Int(cur.rounded()),
            "min": Int(mn.rounded()),
            "max": Int(mx.rounded())
        ])
    }
    var keysToRead: [String] = []
    if let (kt, kb) = readKey(conn, key: "#KEY"), let total = decodeInt(kt, kb), total > 0, total <= 10000 {
        for idx in 0..<UInt32(total) {
            if let k = getKeyAtIndex(conn, index: idx), k.hasPrefix("T") || k == "PM0P" {
                keysToRead.append(k)
            }
        }
    }
    if keysToRead.isEmpty {
        keysToRead = [
            "TB0T", "TB1T", "TB2T", "TC0P", "TC0D", "TC0E", "TC0F",
            "Tp01", "Tp05", "Tp09", "Tp0D", "Tp0H", "Tp0L",
            "Tp0P", "Tp0T", "Tp0X", "Tp0b", "Tp0f", "Tp0j",
            "TG0P", "TG0D", "Tg0f", "Tg0j", "Tg0n", "Tg0r",
            "PM0P", "TP0P", "TA0P", "Ts0P", "Ts1P", "TH0A", "TH0B", "TH0P", "TH0O"
        ]
    }
    var temps: [String: Double] = [:]
    for key in keysToRead {
        if let (t, b) = readKey(conn, key: key), let v = decodeFloat(t, b), v > 5.0, v < 125.0 {
            temps[key] = v
        }
    }
    let payload: [String: Any] = ["fans": fanList, "temps": temps]
    if let data = try? JSONSerialization.data(withJSONObject: payload), let str = String(data: data, encoding: .utf8) {
        print(str)
    }
    exit(0)
}

private func restoreAllFansToAuto(_ conn: io_connect_t) {
    let count: Int
    if let (t, b) = readKey(conn, key: "FNum"), let c = decodeInt(t, b), c > 0, c <= 6 {
        count = c
    } else {
        count = 2
    }
    for i in 0..<count {
        if let modeKey = resolveModeKey(conn, fanIndex: i) {
            _ = writeUInt8(conn, key: modeKey, value: 0)
        } else if let (t, b) = readKey(conn, key: "FS! "), let mask = decodeInt(t, b) {
            _ = writeUInt16(conn, key: "FS! ", value: UInt16(mask) & ~UInt16(1 << i))
        }
    }
    _ = writeUInt8(conn, key: "Ftst", value: 0)
}

private func watchdogPidPath(for parentPid: Int32) -> String {
    "/tmp/fanny-watchdog-\(parentPid).pid"
}

private func ensureWatchdogRunning(parentPid: Int32) {
    guard parentPid > 1 else { return }
    let pidPath = watchdogPidPath(for: parentPid)
    if let content = try? String(contentsOfFile: pidPath, encoding: .utf8),
       let existingPid = Int32(content.trimmingCharacters(in: .whitespacesAndNewlines)),
       existingPid > 1,
       kill(existingPid, 0) == 0 {
        return
    }
    guard let selfPath = CommandLine.arguments.first else { return }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: selfPath)
    proc.arguments = ["watch", "\(parentPid)"]
    proc.standardInput = FileHandle.nullDevice
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    try? proc.run()
}

if args[1] == "watch" {
    guard args.count >= 3, let parentPid = Int32(args[2]), parentPid > 1 else { exit(2) }
    setsid()
    let pidPath = watchdogPidPath(for: parentPid)
    try? "\(getpid())".write(toFile: pidPath, atomically: true, encoding: .utf8)

    while true {
        sleep(2)
        if !FileManager.default.fileExists(atPath: pidPath) {
            break
        }
        if kill(parentPid, 0) != 0 && errno == ESRCH {
            restoreAllFansToAuto(conn)
            try? FileManager.default.removeItem(atPath: pidPath)
            break
        }
    }
    exit(0)
}

guard args.count >= 4, args[1] == "set", let fanIndex = Int(args[2]), fanIndex >= 0, fanIndex <= 5 else {
    fputs("Usage: fanny-smc set <fanIndex> <manual|auto> [rpm_or_allAuto] [parentPid]\n", stderr)
    exit(2)
}

let mode = args[3]
let parentPid: Int32 = (args.count >= 6 ? Int32(args[5]) : nil) ?? 0

if mode == "manual" {
    guard args.count >= 5, let rpm = Float(args[4]) else {
        fputs("Missing target RPM\n", stderr)
        exit(2)
    }
    let (modeOk, errMsg) = trySetManualMode(conn, fanIndex: fanIndex)
    if !modeOk {
        fputs("Manual mode failed: \(errMsg)\n", stderr)
        exit(1)
    }
    let (tgKr, tgRes) = writeFloatOrFpe2(conn, key: "F\(fanIndex)Tg", value: rpm)
    if tgKr != kIOReturnSuccess || tgRes != 0 {
        fputs("Failed to write F\(fanIndex)Tg: kr=\(tgKr) res=\(tgRes)\n", stderr)
        exit(1)
    }
    if parentPid > 1 {
        ensureWatchdogRunning(parentPid: parentPid)
    }
} else if mode == "auto" {
    let allAuto = (args.count >= 5 && args[4] == "1")
    if let modeKey = resolveModeKey(conn, fanIndex: fanIndex) {
        _ = writeUInt8(conn, key: modeKey, value: 0)
    } else if let (t, b) = readKey(conn, key: "FS! "), let mask = decodeInt(t, b) {
        _ = writeUInt16(conn, key: "FS! ", value: UInt16(mask) & ~UInt16(1 << fanIndex))
    }
    if allAuto {
        _ = writeUInt8(conn, key: "Ftst", value: 0)
        if parentPid > 1 {
            try? FileManager.default.removeItem(atPath: watchdogPidPath(for: parentPid))
        }
    }
} else {
    fputs("Unknown mode: \(mode)\n", stderr)
    exit(2)
}
