import CoreMediaIO
import SwiftUI

/// Watching for things worth a message.
@MainActor
final class Watchers: ObservableObject {
    @Published private(set) var camera = false
    private var downloads: DispatchSourceFileSystemObject?
    private var known: Set<String> = []
    private var timers: [Timer] = []
    private var tokens: [NSObjectProtocol] = []
    private var busySince: Date?, lastDisk = Date.distantPast, lastBusy = Date.distantPast, told: Set<String> = [], fullTold = false
    private var cams: [CMIOObjectID] = []

    func start() {
        let c = NSWorkspace.shared.notificationCenter
        tokens.append(
            c.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { n in
                let name = n.userInfo?[NSWorkspace.localizedVolumeNameUserInfoKey] as? String ?? "Drive"
                MainActor.assumeIsolated {
                    Hub.shared.devices.refresh()
                    if Prefs.showDrives {
                        Islands.shared.show(
                            Toast(symbol: "externaldrive.fill", title: name, detail: "Connected. Click to eject later", tab: .devices),
                            for: 3)
                    }
                }
            })
        tokens.append(
            c.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    if Prefs.showSpaces {
                        Islands.shared.show(
                            Toast(symbol: "square.on.square", title: NSWorkspace.shared.frontmostApplication?.localizedName ?? "Desktop"),
                            for: 1)
                    }
                }
            })
        watchCamera()
        update()
    }

    /// Applies settings that need a timer or a folder watch.
    func update() {
        timers.forEach { $0.invalidate() }
        timers = []
        func every(_ s: Double, _ f: @escaping @MainActor () -> Void) {
            let t = Timer.scheduledTimer(withTimeInterval: s, repeats: true) { _ in MainActor.assumeIsolated { f() } }
            t.tolerance = s * 0.1
            timers.append(t)
        }
        if Prefs.lookAway { every(20 * 60) { Self.nudge("eye.fill", "Look at something far away", "For 20 seconds") } }
        if Prefs.standUp { every(Prefs.standMinutes * 60) { Self.nudge("figure.stand", "Time to stand up", "Stretch for a minute") } }
        if Prefs.drinkWater { every(90 * 60) { Self.nudge("drop.fill", "Drink some water", nil) } }
        every(30) { [weak self] in self?.health() }
        downloads?.cancel()
        downloads = nil
        guard Prefs.showDownloads else { return }
        let d = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let fd = open(d.path, O_EVTONLY)
        guard fd >= 0 else { return }
        known = Self.names(d)
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        s.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.changed(d) } }
        s.setCancelHandler { close(fd) }
        s.resume()
        downloads = s
    }
    private static func nudge(_ s: String, _ t: String, _ d: String?) {
        guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 300 else { return }  // nobody is here
        Islands.shared.show(Toast(symbol: s, title: t, detail: d, color: .cyan), for: 8)
    }
    nonisolated static func finished(before: Set<String>, now: Set<String>) -> [String] {
        now.subtracting(before).filter { n in
            !n.hasPrefix(".")
                && !["download", "crdownload", "part", "partial", "tmp", "opdownload"].contains((n as NSString).pathExtension.lowercased())
        }.sorted()
    }
    private static func names(_ d: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? []) }
    private func changed(_ d: URL) {
        let now = Self.names(d)
        let new = Self.finished(before: known, now: now)
        known = now
        guard let n = new.first else { return }
        let u = d.appendingPathComponent(n)
        // Browsers can create an empty file with the final name before the download itself starts.
        if ((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 1) == 0 {
            known.remove(n)
            return
        }
        Hub.shared.tray.add(new.map(d.appendingPathComponent))
        Islands.shared.show(
            Toast(
                symbol: "arrow.down.circle.fill", title: new.count == 1 ? "Download finished" : "\(new.count) downloads finished",
                detail: n, color: .green, tab: .files), for: 4)
    }

    private func health() {
        let h = Hub.shared
        if Prefs.showWarnings {
            h.load.sample()
            if h.load.cpu > 0.9 { if busySince == nil { busySince = Date() } } else { busySince = nil }
            if let b = busySince, Date().timeIntervalSince(b) > 110, Date().timeIntervalSince(lastBusy) > 1800 {
                lastBusy = Date()
                Islands.shared.show(
                    Toast(
                        symbol: "gauge.with.dots.needle.100percent", title: "Your Mac is very busy",
                        detail: "The processor has been full for two minutes", color: .orange, tab: .home), for: 5)
            }
            if Date().timeIntervalSince(lastDisk) > 86400,
                let f = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
                    .volumeAvailableCapacityForImportantUsage, f > 0, f < 10_000_000_000
            {
                lastDisk = Date()
                Islands.shared.show(
                    Toast(
                        symbol: "internaldrive.fill", title: "Disk is almost full",
                        detail: ByteCountFormatter.string(fromByteCount: f, countStyle: .file) + " left", color: .orange), for: 6)
            }
        }
        if Prefs.showPower, let p = h.battery.percent {
            if h.battery.plugged, p >= Prefs.fullLevel {
                if !fullTold {
                    fullTold = true
                    Islands.shared.show(
                        Toast(symbol: "battery.100percent", title: "Charged to \(p)%", detail: "You can unplug", color: .green), for: 4)
                }
            } else if !h.battery.plugged {
                fullTold = false
            }
        }
        guard Prefs.eventAlerts else { return }
        h.agenda.refresh()
        for e in h.agenda.next where !told.contains(e.id) && (0...300).contains(e.start.timeIntervalSinceNow) {
            told.insert(e.id)
            Islands.shared.show(
                Toast(
                    symbol: "calendar", title: e.title,
                    detail: "Starts in \(max(1, Int(e.start.timeIntervalSinceNow / 60))) min" + (e.join != nil ? ", click to join" : ""),
                    color: Look.accent, tab: .calendar, link: e.join), for: 12)
        }
    }

    // MARK: camera

    private func watchCamera() {
        func addr(_ s: Int) -> CMIOObjectPropertyAddress {
            CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(s), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        }
        var a = addr(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(CMIOObjectID(kCMIOObjectSystemObject), &a, 0, nil, &size) == noErr, size > 0 else { return }
        cams = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        CMIOObjectGetPropertyData(CMIOObjectID(kCMIOObjectSystemObject), &a, 0, nil, size, &used, &cams)
        for c in cams {
            var r = addr(kCMIODevicePropertyDeviceIsRunningSomewhere)
            CMIOObjectAddPropertyListenerBlock(c, &r, .main) { [weak self] _, _ in MainActor.assumeIsolated { self?.readCamera() } }
        }
        readCamera(quiet: true)
    }
    private func readCamera(quiet: Bool = false) {
        let on = cams.contains { c in
            var a = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var v: UInt32 = 0
            var u: UInt32 = 0
            return CMIOObjectGetPropertyData(c, &a, 0, nil, 4, &u, &v) == noErr && v != 0
        }
        guard on != camera else { return }
        camera = on
        if !quiet, Prefs.showCamera, Islands.shared.active?.island.tab != .mirror {
            Islands.shared.show(
                Toast(
                    symbol: on ? "video.fill" : "video.slash.fill", title: on ? "Camera is on" : "Camera is off",
                    color: on ? .green : .white), for: 2.5)
        }
    }
}
