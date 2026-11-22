import Foundation
import PanelPilotCore

public enum Requirement: String, Codable, Equatable, Sendable {
    case required
    case optional
}

public enum SettingValue: Equatable, Sendable {
    case bool(Bool)
    case semantic(String)
    case percentRange(min: Int, max: Int)
    case modeManaged
    case userChoice

    public var phrase: String {
        switch self {
        case let .bool(value): return value ? "on" : "off"
        case let .semantic(name): return name
        case let .percentRange(min, max): return "\(min)–\(max)%"
        case .modeManaged: return "left to the monitor"
        case .userChoice: return "left as the user set it"
        }
    }
}

extension SettingValue: Codable {
    private enum Kind: String, Codable { case bool, semantic, percentRange, modeManaged, userChoice }
    private struct Box: Codable {
        var kind: Kind
        var bool: Bool?
        var name: String?
        var min: Int?
        var max: Int?
    }

    public init(from decoder: Decoder) throws {
        let box = try Box(from: decoder)
        switch box.kind {
        case .bool:
            guard let value = box.bool else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bool")) }
            self = .bool(value)
        case .semantic:
            guard let name = box.name else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "name")) }
            self = .semantic(name)
        case .percentRange:
            guard let min = box.min, let max = box.max else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "range"))
            }
            self = .percentRange(min: min, max: max)
        case .modeManaged:
            self = .modeManaged
        case .userChoice:
            self = .userChoice
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case let .bool(value):
            try Box(kind: .bool, bool: value, name: nil, min: nil, max: nil).encode(to: encoder)
        case let .semantic(name):
            try Box(kind: .semantic, bool: nil, name: name, min: nil, max: nil).encode(to: encoder)
        case let .percentRange(min, max):
            try Box(kind: .percentRange, bool: nil, name: nil, min: min, max: max).encode(to: encoder)
        case .modeManaged:
            try Box(kind: .modeManaged, bool: nil, name: nil, min: nil, max: nil).encode(to: encoder)
        case .userChoice:
            try Box(kind: .userChoice, bool: nil, name: nil, min: nil, max: nil).encode(to: encoder)
        }
    }
}

public struct PresetPolicy: Codable, Equatable, Sendable {
    public var unsupported: String
    public var requiredFailure: String

    public init(unsupported: String, requiredFailure: String) {
        self.unsupported = unsupported
        self.requiredFailure = requiredFailure
    }
}

public struct PresetSetting: Codable, Equatable, Sendable {
    public var key: String
    public var requirement: Requirement
    public var value: SettingValue

    public init(key: String, requirement: Requirement, value: SettingValue) {
        self.key = key
        self.requirement = requirement
        self.value = value
    }
}

public struct Preset: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var settings: [PresetSetting]
    public var policy: PresetPolicy

    public init(id: String, name: String, summary: String, settings: [PresetSetting], policy: PresetPolicy) {
        self.id = id
        self.name = name
        self.summary = summary
        self.settings = settings
        self.policy = policy
    }
}

public enum PresetError: Error, Equatable {
    case missingCatalog
    case forbidden(String)
    case invalid([String])
}

public enum PresetValidator {
    public static let knownKeys: Set<String> = [
        "macos.hdr",
        "macos.nightShift",
        "monitor.pictureMode",
        "monitor.brightnessIntelligence",
        "monitor.brightness",
        "monitor.contrast",
        "monitor.colorTemperature",
        "monitor.gamma",
    ]
    public static let semanticNames: Set<String> = [
        "displayHDR", "rec709", "cinemaHDRi", "standard", "user", "lowBlueLight",
        "off", "on", "automatic", "default", "d65", "warm", "normal", "2.2", "2.4",
    ]
    private static let forbiddenKeys: Set<String> = [
        "vcp", "vcpcode", "opcode", "rawcommand", "ddc", "commandbytes", "code",
    ]

    public static func rejectForbiddenKeys(_ data: Data) throws {
        let json = try JSONSerialization.jsonObject(with: data)
        if let key = firstForbidden(json) {
            throw PresetError.forbidden(key)
        }
    }

    public static func validate(_ preset: Preset) -> [String] {
        var errors: [String] = []
        if preset.id.isEmpty { errors.append("id is empty") }
        if preset.policy.unsupported != "skipAndReport" {
            errors.append("unsupported policy must be skipAndReport")
        }
        if preset.policy.requiredFailure != "rollback" {
            errors.append("required failure policy must be rollback")
        }
        if !preset.settings.contains(where: { $0.requirement == .required }) {
            errors.append("a preset needs at least one required setting")
        }
        for setting in preset.settings {
            if !knownKeys.contains(setting.key) { errors.append("unknown setting \(setting.key)") }
            switch setting.value {
            case let .semantic(name):
                if name.lowercased().hasPrefix("0x") || !semanticNames.contains(name) {
                    errors.append("\(setting.key) uses an unverified token \(name)")
                }
            case let .percentRange(min, max):
                if min < 0 || max > 100 || min > max { errors.append("\(setting.key) range is invalid") }
            case .bool, .modeManaged, .userChoice:
                break
            }
        }
        return errors
    }

    private static func firstForbidden(_ value: Any) -> String? {
        if let dictionary = value as? [String: Any] {
            for (key, nested) in dictionary {
                if forbiddenKeys.contains(key.lowercased()) { return key }
                if let found = firstForbidden(nested) { return found }
            }
        } else if let array = value as? [Any] {
            for nested in array {
                if let found = firstForbidden(nested) { return found }
            }
        } else if let string = value as? String, string.lowercased().hasPrefix("0x") {
            return string
        }
        return nil
    }
}

public enum PresetCatalog {
    public static func bundled() throws -> [Preset] {
        guard let url = Bundle.module.url(forResource: "presets", withExtension: "json") else {
            throw PresetError.missingCatalog
        }
        let data = try Data(contentsOf: url)
        try PresetValidator.rejectForbiddenKeys(data)
        let presets = try JSONDecoder().decode([Preset].self, from: data)
        for preset in presets {
            let errors = PresetValidator.validate(preset)
            if !errors.isEmpty { throw PresetError.invalid(errors) }
        }
        return presets
    }
}

public enum PlanOrder {
    public static let rank: [String: Int] = [
        "macos.hdr": 0,
        "monitor.pictureMode": 1,
        "monitor.brightnessIntelligence": 2,
        "monitor.brightness": 3,
        "monitor.contrast": 4,
        "monitor.colorTemperature": 5,
        "monitor.gamma": 6,
        "macos.nightShift": 7,
    ]

    public static func ordered(_ settings: [PresetSetting]) -> [PresetSetting] {
        settings.sorted { (rank[$0.key] ?? 100) < (rank[$1.key] ?? 100) }
    }
}
