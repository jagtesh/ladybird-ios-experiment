// Configure Xcode 14 Simulator's saved portrait layout in the Monterey guest.
// Example: xcrun swift vm_simulator_layout.swift IPAD_UDID IPHONE_UDID
import AppKit
import Foundation

func fail(_ message: String) -> Never {
    fputs("\(message)\n", stderr)
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let preview = arguments.first == "--preview"
let devices = Array(arguments.dropFirst(preview ? 1 : 0))
guard devices.count == 2, devices[0] != devices[1],
      devices.allSatisfy({ UUID(uuidString: $0) != nil }) else {
    fail("Usage: xcrun swift vm_simulator_layout.swift [--preview] LEFT_UDID RIGHT_UDID")
}
guard let screen = NSScreen.main else { fail("No active guest desktop") }

let simctl = Process()
simctl.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
simctl.arguments = ["simctl", "list", "devicetypes", "-j"]
let pipe = Pipe()
simctl.standardOutput = pipe
try simctl.run()
let catalogData = pipe.fileHandleForReading.readDataToEndOfFile()
simctl.waitUntilExit()
guard simctl.terminationStatus == 0, let catalog = try JSONSerialization.jsonObject(with: catalogData) as? [String:[[String:Any]]],
      let types = catalog["devicetypes"] else { fail("Cannot read the CoreSimulator device catalog") }

let sizes: [CGSize] = devices.map { id in
    let home = FileManager.default.homeDirectoryForCurrentUser
    let device = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(id)/device.plist")
    guard let type = NSDictionary(contentsOf: device)?["deviceType"] as? String,
          let bundle = types.first(where: { $0["identifier"] as? String == type })?["bundlePath"] as? String,
          let profile = NSDictionary(contentsOfFile: bundle + "/Contents/Resources/profile.plist"),
          let width = profile["mainScreenWidth"] as? NSNumber,
          let height = profile["mainScreenHeight"] as? NSNumber,
          let scale = profile["mainScreenScale"] as? NSNumber, scale.doubleValue > 0 else {
        fail("Missing simulator device or display profile for \(id)")
    }
    return CGSize(width: width.doubleValue / scale.doubleValue, height: height.doubleValue / scale.doubleValue)
}
let area = screen.visibleFrame
// Reserve a gutter between windows and room for the Simulator toolbar.
let zoom = min(0.75, (area.width - 16) / (sizes[0].width + sizes[1].width),
               (area.height - 64) / max(sizes[0].height, sizes[1].height))
guard zoom > 0 else { fail("Guest desktop is too small") }
print(String(format: "Simulator zoom %.1f%%, %.2f guest backing pixels per iOS point",
             100 * zoom, screen.backingScaleFactor * zoom))
if preview { exit(0) }

let domain = "com.apple.iphonesimulator"
guard NSRunningApplication.runningApplications(withBundleIdentifier: domain).isEmpty else {
    fail("Quit Simulator.app in the guest, then apply the layout and reopen both devices.")
}
let defaults = UserDefaults.standard
var prefs = defaults.persistentDomain(forName: domain) ?? [:]
let configurations = prefs["ScreenConfigurations"] as? [String:[String]] ?? [:]
let matches = configurations.filter { $0.value.first.map { NSRectFromString($0) == screen.frame } ?? false }
guard !matches.isEmpty else { fail("Open Simulator on this guest desktop once, then quit and retry.") }
var devicePrefs = prefs["DevicePreferences"] as? [String:[String:Any]] ?? [:]
for (index, id) in devices.enumerated() {
    let half = sizes[index].width * zoom / 2
    let center = NSPoint(x: index == 0 ? area.minX + half + 3 : area.maxX - half - 3, y: area.midY)
    var entry = devicePrefs[id] ?? [:]
    var geometry = entry["SimulatorWindowGeometry"] as? [String:[String:Any]] ?? [:]
    for key in matches.keys {
        geometry[key] = ["WindowScale": zoom, "WindowCenter": NSStringFromPoint(center)]
    }
    entry["SimulatorWindowGeometry"] = geometry
    devicePrefs[id] = entry
}
prefs["ShowChrome"] = false
prefs["DevicePreferences"] = devicePrefs
defaults.setPersistentDomain(prefs, forName: domain)
guard defaults.synchronize() else { fail("Cannot save Simulator preferences") }
