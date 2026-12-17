import Foundation

/// UserDefaults keys and defaults (read by SwiftUI through @AppStorage).
enum SettingsKey {
    static let serverName = "serverName"
    static let pinEnabled = "pinEnabled"
    static let h265Enabled = "h265Enabled"
    static let resolution = "resolution"        // "WIDTHxHEIGHT"
    static let maxFPS = "maxFPS"
    static let fixedPorts = "fixedPorts"
    static let raopPort = "raopPort"
    static let mirrorPort = "mirrorPort"
    static let timingPort = "timingPort"
    static let controlPort = "controlPort"
    static let dataPort = "dataPort"
    static let debugOverlay = "debugOverlay"
    static let debugLog = "debugLog"
    static let videoSmoothing = "videoSmoothing"
}

enum AppSettings {
    static let defaultName = "AirMirror"

    /// Resolution presets advertised to the client (raop "width"/"height" plist values).
    /// The client never sends more than this; it keeps its own aspect ratio.
    static let resolutions: [(label: String, value: String)] = [
        ("1280 × 720", "1280x720"),
        ("1920 × 1080 (기본)", "1920x1080"),
        ("2388 × 1668 (iPad Pro 11)", "2388x1668"),
        ("2560 × 1440", "2560x1440"),
        ("3840 × 2160 (4K, H.265 필요)", "3840x2160"),
    ]

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            SettingsKey.serverName: defaultName,
            SettingsKey.pinEnabled: false,
            SettingsKey.h265Enabled: true,
            SettingsKey.resolution: "1920x1080",
            SettingsKey.maxFPS: 60,
            SettingsKey.fixedPorts: true,
            SettingsKey.raopPort: 7000,
            SettingsKey.mirrorPort: 7100,
            SettingsKey.timingPort: 7011,
            SettingsKey.controlPort: 6001,
            SettingsKey.dataPort: 6000,
            SettingsKey.debugOverlay: false,
            SettingsKey.debugLog: false,
            SettingsKey.videoSmoothing: true,
        ])
    }

    static func makeConfig() -> AMServerConfig {
        let d = UserDefaults.standard
        let c = AMServerConfig()
        let name = (d.string(forKey: SettingsKey.serverName) ?? "").trimmingCharacters(in: .whitespaces)
        c.name = name.isEmpty ? defaultName : name
        c.pinEnabled = d.bool(forKey: SettingsKey.pinEnabled)
        c.h265Enabled = d.bool(forKey: SettingsKey.h265Enabled)
        let parts = (d.string(forKey: SettingsKey.resolution) ?? "1920x1080").split(separator: "x").compactMap { Int32($0) }
        if parts.count == 2 { c.width = parts[0]; c.height = parts[1] }
        let fps = Int32(d.integer(forKey: SettingsKey.maxFPS))
        c.maxFPS = fps > 0 ? fps : 60
        c.refreshRate = 60
        c.fixedPorts = d.bool(forKey: SettingsKey.fixedPorts)
        c.raopPort = port(d, SettingsKey.raopPort, 7000)
        c.mirrorPort = port(d, SettingsKey.mirrorPort, 7100)
        c.timingPort = port(d, SettingsKey.timingPort, 7011)
        c.controlPort = port(d, SettingsKey.controlPort, 6001)
        c.dataPort = port(d, SettingsKey.dataPort, 6000)
        c.debugLog = d.bool(forKey: SettingsKey.debugLog)
        return c
    }

    /// Identity of a configuration, to detect whether a restart is needed.
    static func key(for c: AMServerConfig) -> String {
        [c.name, "\(c.pinEnabled)", "\(c.h265Enabled)", "\(c.width)x\(c.height)@\(c.refreshRate)/\(c.maxFPS)",
         "\(c.fixedPorts)", "\(c.raopPort),\(c.mirrorPort),\(c.timingPort),\(c.controlPort),\(c.dataPort)",
         "\(c.debugLog)"].joined(separator: "|")
    }

    private static func port(_ d: UserDefaults, _ key: String, _ fallback: Int32) -> Int32 {
        let v = d.integer(forKey: key)
        return (1024...65535).contains(v) ? Int32(v) : fallback
    }
}
