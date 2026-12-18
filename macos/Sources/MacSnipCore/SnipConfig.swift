import Foundation

public enum CaptureMode: String, Codable, CaseIterable, Sendable {
    case rect = "Rect"
    case window = "Window"
    case fullscreen = "Fullscreen"

    public var shortLabel: String {
        switch self {
        case .rect: return "Rect"
        case .window: return "Window"
        case .fullscreen: return "Full"
        }
    }

    public func next() -> CaptureMode {
        switch self {
        case .rect: return .window
        case .window: return .fullscreen
        case .fullscreen: return .rect
        }
    }
}

public struct SnipConfig: Codable, Equatable, Sendable {
    public var mode: CaptureMode
    public var delaySecs: Int
    public var minimizeToTray: Bool
    public var hotkeyEnabled: Bool
    public var penColor: UInt32
    public var penWidth: Double
    public var highlighterColor: UInt32

    public init(
        mode: CaptureMode = .rect,
        delaySecs: Int = 0,
        minimizeToTray: Bool = true,
        hotkeyEnabled: Bool = true,
        penColor: UInt32 = 0xFFE8_1123,
        penWidth: Double = 3.0,
        highlighterColor: UInt32 = 0xFFFF_EA00
    ) {
        self.mode = mode
        self.delaySecs = delaySecs
        self.minimizeToTray = minimizeToTray
        self.hotkeyEnabled = hotkeyEnabled
        self.penColor = penColor
        self.penWidth = penWidth
        self.highlighterColor = highlighterColor
    }

    public static func defaultPath() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("MacSnip", isDirectory: true)
            .appendingPathComponent("config.json")
    }

    public static func load(from url: URL = defaultPath()) -> SnipConfig {
        guard let data = try? Data(contentsOf: url),
              let cfg = try? JSONDecoder().decode(SnipConfig.self, from: data) else {
            return SnipConfig()
        }
        return cfg
    }

    public func save(to url: URL = defaultPath()) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        let tmp = url.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        _ = try? FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    public mutating func cycleDelay() {
        switch delaySecs {
        case 0: delaySecs = 3
        case 3: delaySecs = 5
        case 5: delaySecs = 10
        default: delaySecs = 0
        }
    }
}
