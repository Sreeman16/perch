import SwiftUI

enum Prefs {
    static var d: UserDefaults = .standard
    private static func bool(_ k: String, _ f: Bool) -> Bool { (d.object(forKey: k) as? Bool) ?? f }
    static var allDisplays: Bool { bool("allDisplays", true) }
    static var openOnHover: Bool { bool("openOnHover", false) }
    static var showSound: Bool { bool("showSound", true) }
    static var showPower: Bool { bool("showPower", true) }
    static var clipboard: Bool { bool("clipboard", false) }
    static var showCopies: Bool { bool("showCopies", true) }
    static var songTitle: Bool { bool("songTitle", true) }
    static var snapToNotch: Bool { bool("snapToNotch", true) }
    static var snapKeys: Bool { bool("snapKeys", false) }
    static var switcher: Bool { bool("switcher", false) }
    static var replaceHUD: Bool { bool("replaceHUD", true) }
    static var showCaps: Bool { bool("showCaps", true) }
    static var holdToQuit: Bool { bool("holdToQuit", false) }
    static var showKeys: Bool { bool("showKeys", false) }
    static var typingSounds: Bool { bool("typingSounds", false) }
    static var expandSnippets: Bool { bool("expandSnippets", true) }
    static var markUp: Bool { bool("markUp", false) }
    static var showDrives: Bool { bool("showDrives", true) }
    static var showSpaces: Bool { bool("showSpaces", false) }
    static var showDownloads: Bool { bool("showDownloads", false) }
    static var showWarnings: Bool { bool("showWarnings", true) }
    static var showCamera: Bool { bool("showCamera", true) }
    static var eventAlerts: Bool { bool("eventAlerts", true) }
    static var lookAway: Bool { bool("lookAway", false) }
    static var routineSound: Bool { bool("routineSound", true) }
    static var routineOver: Bool { bool("routineOver", true) }
    static var todoistRemind: Bool { bool("todoistRemind", true) }
    static var medicineNames: Bool { bool("medicineNames", true) }
    static var medicineEarly: Int { Int(number("medicineEarly", 7)) }
    static var quickAdd: Bool { bool("quickAdd", true) }
    static var standUp: Bool { bool("standUp", false) }
    static var drinkWater: Bool { bool("drinkWater", false) }
    static var cleanLinks: Bool { bool("cleanLinks", false) }
    static var lyrics: Bool { bool("lyrics", false) }
    static var desktopLyrics: Bool { bool("desktopLyrics", false) }
    static var listening: Bool { bool("listening", false) }
    static var floatingPlayer: Bool { bool("floatingPlayer", false) }
    static var screenTime: Bool { bool("screenTime", false) }
    static var hideIcons: Bool { bool("hideIcons", false) }
    static var hideNotch: Bool { bool("hideNotch", false) }
    static var ripples: Bool { bool("ripples", false) }
    static var mirrorAlerts: Bool { bool("mirrorAlerts", true) }
    static var agentAlerts: Bool { bool("agentAlerts", false) }
    static var lockWidgets: Bool { bool("lockWidgets", false) }
    static var pet: Bool { bool("pet", false) }
    static var dragAnywhere: Bool { bool("dragAnywhere", false) }
    static var smoothScroll: Bool { bool("smoothScroll", false) }
    static var hyper: Bool { bool("hyper", false) }
    static var wheel: Bool { bool("wheel", false) }
    static var agentApprove: Bool { bool("agentApprove", false) }
    static var receiveNearby: Bool { bool("receiveNearby", false) }
    static var faceUnlock: Bool { bool("faceUnlock", false) }
    static var dictation: Bool { bool("dictation", false) }
    static var spotlight: Bool { bool("spotlight", false) }
    static var plainPaste: Bool { bool("plainPaste", false) }
    static var fullAlert: Bool { bool("fullAlert", false) }
    static var nextInMenuBar: Bool { bool("nextInMenuBar", false) }
    static var invisible: Bool { bool("invisible", false) }
    private static func number(_ k: String, _ f: Double) -> Double {
        let v = d.double(forKey: k)
        return v > 0 ? v : f
    }
    static var standMinutes: Double { number("standMinutes", 60) }
    static var focusMinutes: Double { number("focusMinutes", 25) }
    static var breakMinutes: Double { number("breakMinutes", 5) }
    static var fullLevel: Int { Int(number("fullLevel", 100)) }
    static var city: String { d.string(forKey: "city") ?? "" }
    // Files and controls
    static var shake: Bool { bool("shake", true) }
    static var keepFiles: Bool { bool("keepFiles", true) }
    static var knock: Bool { bool("knock", false) }
    static var knockLevel: Int { (d.object(forKey: "knockLevel") as? Int) ?? 1 }
    static var knockKey: Int { d.integer(forKey: "knockKey") }
    static func deed(_ n: Int) -> Deed {
        Deed(rawValue: d.string(forKey: "deed\(n)") ?? "") ?? [.none, .play, .mic][min(max(n, 1), 3) - 1]
    }
    static var edgeSliders: Bool { bool("edgeSliders", false) }
    static var lens: Bool { bool("lens", true) }
    static var lensZoom: Double { min(max(number("lensZoom", 3), 1.5), 10) }
    static var showVPN: Bool { bool("showVPN", true) }
    static var showBuilds: Bool { bool("showBuilds", true) }
    static var textActions: Bool { bool("textActions", true) }
    static var textActionsAuto: Bool { bool("textActionsAuto", false) }
    static var halo: Bool { bool("halo", false) }
    static var trail: Bool { bool("trail", false) }
    static var hidePointer: Bool { bool("hidePointer", false) }
    static var scrollReach: Double { number("scrollReach", 3) }
    static var scrollEase: Double { number("scrollEase", 0.14) }
    static var watermark: Bool { bool("watermark", false) }
    static var showOrders: Bool { bool("showOrders", true) }
    static var syncItems: Bool { bool("syncItems", false) }
    static var syncSettings: Bool { bool("syncSettings", false) }
    // How the notch looks and moves
    static var pace: Double { number("pace", 0.36) }
    static var panelWidth: Double { number("panelWidth", 676) }
    static var panelHeight: Double { number("panelHeight", 300) }
    static var pillSize: Double { number("pillSize", 132) }
    static var topOffset: Double { number("topOffset", 0) }
    static var closeDelay: Double { number("closeDelay", 0.45) }
    static var hoverDelay: Double { number("hoverDelay", 0.18) }
    static var popupTime: Double { number("popupTime", 1) }
    static var popupEverywhere: Bool { bool("popupEverywhere", false) }
    static var haptics: Bool { bool("haptics", false) }
    static var overFullScreen: Bool { bool("overFullScreen", false) }
    static var mono: Bool { bool("mono", false) }
    static var rounded: Bool { bool("rounded", false) }
    static var glass: Bool { bool("glass", false) }
    static var glassWidgets: Bool { bool("glassWidgets", false) }
    static var tabName: Bool { bool("tabName", true) }
    static var lockSounds: Bool { bool("lockSounds", false) }
    static var beside: String { d.string(forKey: "beside") ?? "none" }
    static var hiddenDisplays: Set<String> { Set((d.string(forKey: "hiddenDisplays") ?? "").split(separator: "\n").map(String.init)) }
    static func headerButton(_ n: String) -> Bool { bool("header-" + n, true) }
    static var fahrenheit: Bool { bool("fahrenheit", Locale.current.measurementSystem == .us) }
}
