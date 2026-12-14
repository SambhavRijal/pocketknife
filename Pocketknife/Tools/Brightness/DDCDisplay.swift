import CoreGraphics
import Foundation
import IOKit
import os
import PocketknifeKit

// Hardware brightness for external monitors over DDC/CI on Apple Silicon.
//
// Apple Silicon Macs expose each external display link as a `DCPAVServiceProxy` in the I/O
// Registry. The private IOAVService functions in IOKit (looked up with dlsym, so nothing
// breaks if they disappear) send raw I²C packets to the monitor's DDC/CI address, where VCP
// feature 0x10 is luminance.
//
// Packet format, timing, retries and the display ↔ service matching follow MonitorControl's
// Arm64DDC.swift (MIT License, © MonitorControl: @JoniVR, @theOneyouseek, @waydabber and others),
// https://github.com/MonitorControl/MonitorControl

/// What the framebuffer in front of an IOAVService says about its monitor. Used to pair the
/// service with a `CGDirectDisplayID`, the way MonitorControl does.
struct DDCProductAttributes: Sendable {
    /// "EDID UUID": hex digits laid out from the EDID (vendor, product, date, image size).
    var edidUUID: String = ""
    /// The framebuffer's I/O Registry path; macOS reports the same path as the display's
    /// IODisplayLocation, so it's the strongest match.
    var ioDisplayLocation: String = ""
    var productName: String = ""
    var serial: Int64 = 0
    /// Order of the framebuffer in the registry walk, so two services are never given out twice.
    var serviceLocation: Int = 0
    var name: String? { productName.isEmpty ? nil : productName }
}

/// One external monitor reachable over DDC/CI. Thread-safe: reads happen on a background
/// task while probing, and writes run on the display's own serial queue.
final class DDCDisplay: @unchecked Sendable {
    let attributes: DDCProductAttributes?

    /// The IOAVServiceRef (a CF object), owned by this instance.
    private let service: AnyObject
    /// One queue for every monitor: like MonitorControl's global DDC queue, I²C transfers to
    /// different displays never overlap.
    private static let queue = DispatchQueue(label: "Pocketknife.DDC", qos: .userInitiated)
    private let lock = NSLock()
    private var maximum: UInt16 = 100
    private var pending: UInt16?
    private var isWriting = false

    /// Minimum gap between two writes; monitors drop or garble packets sent faster.
    private static let writeInterval: useconds_t = 70_000
    private static let luminanceCode: UInt8 = 0x10
    /// 7-bit I²C address of a monitor's DDC/CI interface.
    private static let chipAddress: UInt32 = 0x37
    /// The host's sub-address byte (DDC/CI "source address").
    private static let hostAddress: UInt8 = 0x51
    /// 0x37 shifted to an 8-bit write address; it seeds the checksum.
    private static let destinationByte: UInt8 = 0x6E

    fileprivate init(service: AnyObject, attributes: DDCProductAttributes?) {
        self.service = service
        self.attributes = attributes
    }

    // MARK: Brightness

    /// Reads the monitor's luminance and remembers its maximum. Returns 0...1, or nil when the
    /// monitor doesn't answer (no DDC/CI, or the port doesn't pass it through). Blocking — call
    /// it off the main thread.
    func probe() -> Double? {
        guard let reading = readVCP(Self.luminanceCode) else { return nil }
        lock.lock()
        maximum = reading.maximum
        lock.unlock()
        return Double(reading.current) / Double(reading.maximum)
    }

    /// Queues a luminance write (0...1). Writes are spaced out on a background queue and only
    /// the latest value is sent, so dragging a slider never piles up packets.
    func setLevel(_ level: Double) {
        let clamped = min(max(level, 0), 1)
        lock.lock()
        let target = UInt16((clamped * Double(maximum)).rounded())
        pending = target
        let needsDrain = !isWriting
        if needsDrain { isWriting = true }
        lock.unlock()

        if needsDrain {
            Self.queue.async { [self] in drain() }
        }
    }

    private func drain() {
        while true {
            lock.lock()
            guard let value = pending else {
                isWriting = false
                lock.unlock()
                return
            }
            pending = nil
            lock.unlock()

            if !writeVCP(Self.luminanceCode, value: value) {
                usleep(20_000)
                _ = writeVCP(Self.luminanceCode, value: value)
            }
            usleep(Self.writeInterval)
        }
    }

    // MARK: DDC/CI packets

    private func writeVCP(_ code: UInt8, value: UInt16) -> Bool {
        // Length byte (0x80 | 4), "Set VCP Feature" opcode, code, value high, value low.
        var packet: [UInt8] = [0x84, 0x03, code, UInt8(value >> 8), UInt8(value & 0xFF)]
        packet.append(Self.checksum(packet))
        // Many monitors silently drop a Set VCP that arrives right after another I²C transfer,
        // and IOAVServiceWriteI2C still reports success. Sending it twice with a short gap
        // before each copy is what reliable DDC tools do; setting the same value twice is harmless.
        var succeeded = false
        for _ in 0..<2 {
            usleep(10_000)
            if send(packet) { succeeded = true }
        }
        Self.log.debug("DDC set VCP 0x\(String(code, radix: 16), privacy: .public) = \(value, privacy: .public) on \(self.attributes?.name ?? "?", privacy: .public): \(succeeded ? "ok" : "failed", privacy: .public)")
        return succeeded
    }

    private static let log = Logger(subsystem: "com.sambhavrijal.Pocketknife", category: "Brightness")

    private func readVCP(_ code: UInt8) -> (current: UInt16, maximum: UInt16)? {
        guard let functions = IOAVBridge.functions else { return nil }
        for _ in 0..<5 {
            // Length byte (0x80 | 2), "Get VCP Feature" opcode, code. Sent twice like a write.
            var request: [UInt8] = [0x82, 0x01, code]
            // A Get VCP request's checksum is seeded with the destination byte alone (0x6E),
            // unlike a Set VCP, which also folds in the 0x51 source address.
            request.append(request.reduce(Self.destinationByte) { $0 ^ $1 })
            var sent = false
            for _ in 0..<2 {
                usleep(10_000)
                if send(request) { sent = true }
            }
            guard sent else {
                usleep(20_000)
                continue
            }
            // The monitor needs ~40 ms to prepare its reply.
            usleep(50_000)

            // Replies are read from sub-address 0, and must carry a valid checksum (seeded with
            // the 0x50 "virtual host" address). Without this check, noise on a link that isn't
            // really the monitor's could pass as a reading, and every later write would go nowhere.
            var reply = [UInt8](repeating: 0, count: 11)
            let pointer = Unmanaged.passUnretained(service).toOpaque()
            let status = reply.withUnsafeMutableBytes { buffer -> Int32 in
                guard let base = buffer.baseAddress else { return -1 }
                return functions.read(pointer, Self.chipAddress, 0, base, UInt32(buffer.count))
            }
            if status == 0, Self.replyChecksumIsValid(reply), let parsed = Self.parseReply(reply, code: code) {
                Self.log.debug("DDC read VCP 0x\(String(code, radix: 16), privacy: .public) on \(self.attributes?.name ?? "?", privacy: .public): \(parsed.current, privacy: .public)/\(parsed.maximum, privacy: .public)")
                return parsed
            }
            Self.log.debug("DDC read attempt failed on \(self.attributes?.name ?? "?", privacy: .public): status \(status, privacy: .public), bytes \(reply.map { String(format: "%02x", $0) }.joined(separator: " "), privacy: .public)")
            usleep(20_000)
        }
        return nil
    }

    /// A Get VCP reply is 11 bytes: source, length, 8 data bytes, checksum over everything
    /// before it, seeded with 0x50.
    private static func replyChecksumIsValid(_ reply: [UInt8]) -> Bool {
        guard reply.count >= 2 else { return false }
        let computed = reply.dropLast().reduce(UInt8(0x50)) { $0 ^ $1 }
        return computed == reply[reply.count - 1]
    }

    private func send(_ packet: [UInt8]) -> Bool {
        guard let functions = IOAVBridge.functions else { return false }
        var bytes = packet
        let pointer = Unmanaged.passUnretained(service).toOpaque()
        let status = bytes.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return -1 }
            return functions.write(pointer, Self.chipAddress, UInt32(Self.hostAddress), base, UInt32(buffer.count))
        }
        return status == 0
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt8 {
        bytes.reduce(destinationByte ^ hostAddress) { $0 ^ $1 }
    }

    /// Finds a "VCP Feature Reply" (opcode 0x02, result 0x00, our code, type, max hi/lo,
    /// current hi/lo) anywhere in the buffer; some adapters prepend extra bytes.
    private static func parseReply(_ bytes: [UInt8], code: UInt8) -> (current: UInt16, maximum: UInt16)? {
        guard bytes.count >= 8 else { return nil }
        for index in 0...(bytes.count - 8) where bytes[index] == 0x02 && bytes[index + 1] == 0x00 && bytes[index + 2] == code {
            let maximum = UInt16(bytes[index + 4]) << 8 | UInt16(bytes[index + 5])
            let current = UInt16(bytes[index + 6]) << 8 | UInt16(bytes[index + 7])
            guard maximum > 0, current <= maximum else { continue }
            return (current, maximum)
        }
        return nil
    }
}

// MARK: - Discovery

enum DDCDiscovery {
    /// Every external display link that has an IOAVService, with the details of the framebuffer
    /// in front of it. Walks the I/O Registry by entry name; call it off the main thread.
    static func externalServices() -> [DDCDisplay] {
        guard let functions = IOAVBridge.functions else { return [] }

        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS
        else { return [] }
        defer { IOObjectRelease(iterator) }

        var results: [DDCDisplay] = []
        // A framebuffer comes before the AV service proxies of its link, so its details apply
        // to every proxy until the next framebuffer.
        var current = DDCProductAttributes()
        var serviceLocation = 0
        var nameBuffer = [CChar](repeating: 0, count: 128)

        while true {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            defer { IOObjectRelease(entry) }
            guard IORegistryEntryGetName(entry, &nameBuffer) == KERN_SUCCESS else { continue }
            let name = String(cString: nameBuffer)

            if name.contains("AppleCLCD2") || name.contains("IOMobileFramebufferShim") {
                current = framebufferAttributes(of: entry)
                serviceLocation += 1
                current.serviceLocation = serviceLocation
            } else if name.contains("DCPAVServiceProxy") {
                let location = property(entry, "Location") as? String
                guard location == "External", let raw = functions.create(nil, entry) else { continue }
                let service = Unmanaged<AnyObject>.fromOpaque(raw).takeRetainedValue()
                results.append(DDCDisplay(service: service, attributes: current))
            }
        }
        return results
    }

    /// Scores every display/service pair and hands out the best-scoring pairs first, never
    /// giving one display or one framebuffer twice.
    static func match(_ services: [DDCDisplay], to displays: [CGDirectDisplayID]) -> [CGDirectDisplayID: DDCDisplay] {
        var candidates: [(score: Int, display: CGDirectDisplayID, service: DDCDisplay)] = []
        for display in displays {
            let info = CoreDisplayInfo.dictionary(for: display)
            for service in services {
                guard let attributes = service.attributes else { continue }
                let score = matchScore(info: info, attributes: attributes)
                if score > 0 { candidates.append((score, display, service)) }
            }
        }
        candidates.sort { $0.score > $1.score }

        var result: [CGDirectDisplayID: DDCDisplay] = [:]
        var takenLocations = Set<Int>()
        for candidate in candidates {
            let location = candidate.service.attributes?.serviceLocation ?? 0
            guard result[candidate.display] == nil, !takenLocations.contains(location) else { continue }
            result[candidate.display] = candidate.service
            takenLocations.insert(location)
        }
        return result
    }

    /// Same weighting as MonitorControl: one point per matching EDID field (vendor, product,
    /// manufacture date, image size), ten for the same registry path, one each for name and serial.
    private static func matchScore(info: [String: Any], attributes: DDCProductAttributes) -> Int {
        func int64(_ key: String) -> Int64? { (info[key] as? NSNumber)?.int64Value }
        var score = 0

        if let year = int64("DisplayYearManufacture"), let week = int64("DisplayWeekManufacture"),
           let vendor = int64("DisplayVendorID"), let product = int64("DisplayProductID"),
           let height = int64("DisplayVerticalImageSize"), let width = int64("DisplayHorizontalImageSize") {
            let vendor16 = UInt16(max(0, min(vendor, 65_535)))
            let product16 = UInt16(max(0, min(product, 65_535)))
            let keys: [(key: String, location: Int)] = [
                (String(format: "%04X", vendor16), 0),
                (String(format: "%02X%02X", UInt8(product16 & 0xFF), UInt8(product16 >> 8)), 4),
                (String(format: "%02X%02X", UInt8(max(0, min(week, 255))), UInt8(max(0, min(year - 1990, 255)))), 19),
                (String(format: "%02X%02X", UInt8(max(0, min(width / 10, 255))), UInt8(max(0, min(height / 10, 255)))), 30),
            ]
            let uuid = attributes.edidUUID
            for item in keys where item.key != "0000" && uuid.count >= item.location + 4 {
                let start = uuid.index(uuid.startIndex, offsetBy: item.location)
                let end = uuid.index(start, offsetBy: 4)
                if String(uuid[start..<end]) == item.key { score += 1 }
            }
        }
        if !attributes.ioDisplayLocation.isEmpty, let location = info["IODisplayLocation"] as? String,
           location == attributes.ioDisplayLocation {
            score += 10
        }
        if !attributes.productName.isEmpty, let names = info["DisplayProductName"] as? [String: String],
           let name = names["en_US"] ?? names.values.first,
           name.lowercased() == attributes.productName.lowercased() {
            score += 1
        }
        if attributes.serial != 0, let serial = int64("DisplaySerialNumber"), serial == attributes.serial {
            score += 1
        }
        return score
    }

    private static func framebufferAttributes(of entry: io_registry_entry_t) -> DDCProductAttributes {
        var attributes = DDCProductAttributes()
        if let uuid = property(entry, "EDID UUID") as? String {
            attributes.edidUUID = uuid
        }
        var path = [CChar](repeating: 0, count: 512)
        if IORegistryEntryGetPath(entry, kIOServicePlane, &path) == KERN_SUCCESS {
            attributes.ioDisplayLocation = String(cString: path)
        }
        if let display = property(entry, "DisplayAttributes") as? [String: Any],
           let product = display["ProductAttributes"] as? [String: Any] {
            attributes.productName = product["ProductName"] as? String ?? ""
            attributes.serial = (product["SerialNumber"] as? NSNumber)?.int64Value ?? 0
        }
        return attributes
    }

    /// Reads a property from the entry or, like MonitorControl, from its children.
    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntrySearchCFProperty(entry, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                        IOOptionBits(kIORegistryIterateRecursively))
    }
}

/// `CoreDisplay_DisplayCreateInfoDictionary`, the private call MonitorControl uses to get a
/// display's EDID details and registry location. Looked up at runtime.
private enum CoreDisplayInfo {
    private typealias Create = @convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?

    private static let create: Create? = {
        guard let handle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY),
              let symbol = dlsym(handle, "CoreDisplay_DisplayCreateInfoDictionary")
        else { return nil }
        return unsafeBitCast(symbol, to: Create.self)
    }()

    static func dictionary(for display: CGDirectDisplayID) -> [String: Any] {
        guard let create, let info = create(display)?.takeRetainedValue() as? [String: Any] else { return [:] }
        return info
    }
}

// MARK: - IOAVService functions

private enum IOAVBridge {
    typealias Create = @convention(c) (UnsafeRawPointer?, io_service_t) -> UnsafeMutableRawPointer?
    typealias Transfer = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> Int32

    struct Functions {
        let create: Create
        let write: Transfer
        let read: Transfer
    }

    static let functions: Functions? = {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY),
              let createSymbol = dlsym(handle, "IOAVServiceCreateWithService"),
              let writeSymbol = dlsym(handle, "IOAVServiceWriteI2C"),
              let readSymbol = dlsym(handle, "IOAVServiceReadI2C")
        else { return nil }
        return Functions(create: unsafeBitCast(createSymbol, to: Create.self),
                         write: unsafeBitCast(writeSymbol, to: Transfer.self),
                         read: unsafeBitCast(readSymbol, to: Transfer.self))
    }()
}
