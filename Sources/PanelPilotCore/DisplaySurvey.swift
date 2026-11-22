import AppKit
import CoreGraphics
import Foundation

public enum DisplaySurvey {
    public static func online() -> [DisplaySnapshot] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: CGDisplayCount = 0
        guard CGGetOnlineDisplayList(16, &ids, &count) == .success else { return [] }
        return (0..<Int(count)).compactMap { snapshot(ids[$0]) }
    }

    public static func preferred(_ displays: [DisplaySnapshot]) -> DisplaySnapshot? {
        displays.first(where: \.isBenQ) ?? displays.first(where: { !$0.isBuiltin }) ?? displays.first
    }

    public static func snapshot(_ id: CGDirectDisplayID) -> DisplaySnapshot? {
        let vendor = CGDisplayVendorNumber(id)
        let model = CGDisplayModelNumber(id)
        let bounds = CGDisplayBounds(id)
        var width = Int(bounds.width)
        var height = Int(bounds.height)
        var refresh = 0.0
        if let mode = CGDisplayCopyDisplayMode(id) {
            width = mode.width
            height = mode.height
            refresh = mode.refreshRate
        }
        let screen = NSScreen.screens.first { screen in
            (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
        return DisplaySnapshot(
            id: id,
            name: screen?.localizedName ?? "Display \(id)",
            isBuiltin: CGDisplayIsBuiltin(id) != 0,
            vendorID: vendor,
            modelID: model,
            vendorCode: pnp(vendor),
            uuid: uuidString(id),
            width: width,
            height: height,
            refreshHz: refresh,
            edrPotential: screen.map { Double($0.maximumPotentialExtendedDynamicRangeColorComponentValue) },
            edrCurrent: screen.map { Double($0.maximumExtendedDynamicRangeColorComponentValue) },
            edrReference: screen.map { Double($0.maximumReferenceExtendedDynamicRangeColorComponentValue) }
        )
    }

    public static func edrIsActive(_ display: DisplaySnapshot?) -> Bool {
        guard let current = display?.edrCurrent else { return false }
        return current > 1.05
    }

    private static func pnp(_ vendor: UInt32) -> String {
        func letter(_ value: UInt32) -> Character {
            return Character(UnicodeScalar(UInt8((value & 0x1F) + 64)))
        }
        return String([letter(vendor >> 10), letter(vendor >> 5), letter(vendor)])
    }

    private static func uuidString(_ id: CGDirectDisplayID) -> String {
        guard let unmanaged = CGDisplayCreateUUIDFromDisplayID(id) else { return "" }
        let uuid = unmanaged.takeRetainedValue()
        return CFUUIDCreateString(nil, uuid) as String? ?? ""
    }
}
