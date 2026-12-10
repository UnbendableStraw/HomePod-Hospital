import Foundation
import IOKit
import IOKit.usb
import HomePodRestoreCore

/// Watches for Apple mobile devices (HomePods in DFU / recovery / restore
/// mode, and booted into audioOS) on every USB port. Polling once a second is
/// simple and reliable across the frequent re-enumerations a restore causes.
///
/// A booted pod is "AudioAccessory" with product ID 0x12AC or 0x12B0 and its
/// 40-hex UDID as the serial string (R46.2, R46.3) — both inside the 0x12xx
/// range matched below, so nothing here has to know the two IDs; the mode
/// comes from `ConnectedDevice.mode`, which reads the serial. The serial is
/// what the Device Log, NAND health and crash-report pull hand to lockdown
/// tools, so it is read from both property names IOKit has used for it.
final class USBMonitor {
    private let queue = DispatchQueue(label: "HomePodRestore.USBMonitor")
    private var timer: DispatchSourceTimer?
    private var last: [ConnectedDevice] = []
    private let onChange: ([ConnectedDevice]) -> Void

    init(onChange: @escaping ([ConnectedDevice]) -> Void) {
        self.onChange = onChange
    }

    func start() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: .milliseconds(1000))
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }

    func stop() { timer?.cancel(); timer = nil }

    private func poll() {
        let now = Self.scan()
        if now != last {
            last = now
            let snapshot = now
            DispatchQueue.main.async { self.onChange(snapshot) }
        }
    }

    static func scan() -> [ConnectedDevice] {
        var found: [ConnectedDevice] = []
        for className in ["IOUSBHostDevice", "IOUSBDevice"] {
            // Note: adding idVendor to the matching dictionary returns nothing on
            // current macOS (IOUSBHostDevice), so match the class and filter here.
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }
            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                guard intProperty(service, kUSBVendorID) == 0x05AC,
                      let pid = intProperty(service, kUSBProductID),
                      (0x1200...0x12FF).contains(pid) else { continue }
                let location = UInt32(truncatingIfNeeded: intProperty(service, kUSBDevicePropertyLocationID) ?? 0)
                if found.contains(where: { $0.locationID == location }) { continue }
                let serial = stringProperty(service, kUSBSerialNumberString)
                    ?? stringProperty(service, "USB Serial Number") ?? ""
                let name = stringProperty(service, kUSBProductString)
                    ?? stringProperty(service, "USB Product Name") ?? "Apple device"
                var speed = intProperty(service, "Device Speed")
                if speed == nil, let s = intProperty(service, "USBSpeed") {
                    // IOUSBHost: 1 full, 2 low, 3 high, 4+ super → legacy 0 low, 1 full, 2 high, 3 super
                    speed = [1: 1, 2: 0, 3: 2][s] ?? (s >= 4 ? 3 : nil)
                }
                found.append(ConnectedDevice(locationID: location, productID: pid, productName: name, serial: serial, speed: speed))
            }
            if !found.isEmpty { break }
        }
        return found.sorted { $0.locationID < $1.locationID }
    }

    private static func property(_ service: io_service_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func intProperty(_ service: io_service_t, _ key: String) -> Int? {
        (property(service, key) as? NSNumber)?.intValue
    }

    private static func stringProperty(_ service: io_service_t, _ key: String) -> String? {
        property(service, key) as? String
    }
}
