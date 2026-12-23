import Combine
import IOKit
import SwiftUI

/// Reads fan speeds. Changing them goes through a small helper that runs as administrator, installed only when asked for.
@MainActor
final class Fans: ObservableObject {
    static let shared = Fans()
    struct Fan: Equatable { var now: Double, low: Double, high: Double }
    @Published private(set) var fans: [Fan] = []
    @Published private(set) var share: Double?
    @Published private(set) var problem: String?
    private var renew: Timer?
    nonisolated static let tool = "/Library/PrivilegedHelperTools/local.perch.fans",
        plist = "/Library/LaunchDaemons/local.perch.fans.plist", socket = "/var/run/local.perch.fans.sock"
    static var installed: Bool { FileManager.default.fileExists(atPath: tool) }

    private lazy var port: io_connect_t = {
        var c: io_connect_t = 0
        let s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        defer { IOObjectRelease(s) }
        IOServiceOpen(s, mach_task_self_, 0, &c)
        return c
    }()
    private func read(_ k: String) -> Double? {
        func go(_ cmd: UInt8, _ size: UInt32) -> [UInt8]? {
            var i = [UInt8](repeating: 0, count: 80)
            var o = i
            var n = 80
            i.withUnsafeMutableBytes { b in
                b.storeBytes(of: k.utf8.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }, toByteOffset: 0, as: UInt32.self)
                b.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
                b[42] = cmd
            }
            return IOConnectCallStructMethod(port, 2, i, 80, &o, &n) == 0 && o[40] == 0 ? o : nil
        }
        guard port != 0, let f = go(9, 0) else { return nil }
        let size = f.withUnsafeBytes { $0.load(fromByteOffset: 28, as: UInt32.self) }
        guard let v = go(5, size) else { return nil }
        return size == 4 ? Double(v.withUnsafeBytes { $0.load(fromByteOffset: 48, as: Float.self) }) : Double(v[48])
    }
    func refresh() {
        let n = Int(read("FNum") ?? 0)
        fans = (0..<min(n, 4)).compactMap { i in
            guard let a = read("F\(i)Ac"), let l = read("F\(i)Mn"), let h = read("F\(i)Mx"), h > l else { return nil }
            return Fan(now: a, low: l, high: h)
        }
    }

    /// 0 to 1 of the range above macOS's own minimum. Nil gives the fans back.
    func set(_ v: Double?) {
        share = v
        renew?.invalidate()
        renew = nil
        guard let v else {
            send("auto") { _ in }
            return
        }
        push(v)
        // The helper lets go by itself if this stops, for example when Perch quits.
        renew = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { if let s = Fans.shared.share { Fans.shared.push(s) } }
        }
    }
    private func push(_ v: Double) {
        send(String(format: "hold %.2f", v)) { [weak self] ok in
            guard let self, self.share != nil else { return }
            self.problem = ok ? nil : "macOS is controlling the fans right now"
            if !ok {
                self.share = nil
                self.renew?.invalidate()
                self.renew = nil
            }
        }
    }
    func send(_ s: String, _ done: @escaping @MainActor (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            var ok = false
            if let a = Wire.address(Self.socket) {
                let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
                var on: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                var t = timeval(tv_sec: 20, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
                if Wire.with(a, { connect(fd, $0, $1) }) == 0, Wire.write(fd, Data(s.utf8)) {
                    var b = [UInt8](repeating: 0, count: 8)
                    ok = Darwin.read(fd, &b, 8) > 0 && b[0] == UInt8(ascii: "o")
                }
                close(fd)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(ok) } }
        }
    }

    // MARK: the helper

    nonisolated static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    /// The copy is checked after root has it, so it can't be swapped on the way.
    nonisolated static func installScript(from: String, app: String) -> String? {
        guard app.contains("identifier \"local.perch.app\""), app.contains("certificate leaf") else { return nil }
        let helper = app.replacingOccurrences(of: "local.perch.app", with: "local.perch.fans")
        let job =
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?><!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\"><plist version=\"1.0\"><dict><key>Label</key><string>local.perch.fans</string><key>ProgramArguments</key><array><string>\(tool)</string></array><key>RunAtLoad</key><true/><key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict><key>ThrottleInterval</key><integer>30</integer></dict></plist>"
        return [
            "set -e", "umask 022", "T=$(/usr/bin/mktemp -d /var/root/perch.XXXXXX)", "trap '/bin/rm -rf \"$T\"' EXIT",
            "/bin/cp \(quote(from)) \"$T/fans\"", "/usr/bin/codesign --verify --strict -R=\(quote(helper)) \"$T/fans\"",
            "/bin/launchctl bootout system/local.perch.fans 2>/dev/null || true", "/bin/mkdir -p /Library/PrivilegedHelperTools",
            "/usr/bin/install -o root -g wheel -m 755 \"$T/fans\" \(tool)",
            "/usr/bin/printf %s \(quote(app)) > \(tool).requirement", "/usr/bin/printf %s \(quote(job)) > \(plist)",
            "/usr/sbin/chown root:wheel \(tool).requirement \(plist)", "/bin/chmod 644 \(tool).requirement \(plist)",
            "/bin/launchctl bootstrap system \(plist)",
        ].joined(separator: "\n")
    }
    nonisolated static let removeScript =
        "/bin/launchctl bootout system/local.perch.fans 2>/dev/null; if [ -f /var/db/local.perch.lid ]; then /usr/bin/pmset -a disablesleep 0; fi; /bin/rm -f /var/db/local.perch.lid \(tool) \(tool).requirement \(plist) \(socket)"
    /// macOS shows its own password window; Perch never sees what is typed.
    static func asAdmin(_ script: String, _ why: String) async -> Bool {
        await Shell.run(
            "/usr/bin/osascript",
            [
                "-e", "on run a", "-e", "do shell script (item 1 of a) with prompt (item 2 of a) with administrator privileges", "-e",
                "end run", script, why,
            ]
        ).code == 0
    }
    func install(_ done: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard let u = Bundle.main.url(forResource: "perch-fans", withExtension: nil), let r = Wire.requirementText(),
            let s = Self.installScript(from: u.path, app: r)
        else {
            problem = "This copy of \(appName) isn’t signed, so it can’t install the helper"
            return done(false)
        }
        Task { @MainActor in
            problem =
                await Self.asAdmin(
                    s, "\(appName) wants to install a helper that can speed up the fans and keep this Mac awake with its lid closed.")
                ? nil : "The helper wasn’t installed"
            objectWillChange.send()
            if Self.installed { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            done(Self.installed && problem == nil)
        }
    }
    func uninstall() {
        set(nil)
        Lid.shared.stop()
        Task { @MainActor in
            _ = await Self.asAdmin(Self.removeScript, "\(appName) wants to remove its helper.")
            objectWillChange.send()
        }
    }
}

struct PowerTab: View {
    @ObservedObject private var charge = Charge.shared
    @ObservedObject private var fans = Fans.shared
    @ObservedObject private var lid = Lid.shared
    @ObservedObject private var battery = Hub.shared.battery
    @State private var saving = ProcessInfo.processInfo.isLowPowerModeEnabled
    @State private var drag: Double?
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    var body: some View {
        HStack(spacing: 8) {
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Battery").font(.system(size: 13, weight: .semibold))
                    Text(battery.percent.map { "\($0)%" } ?? "No battery").font(.system(size: 30, weight: .semibold)).monospacedDigit()
                    if let l = charge.limit {
                        Text(l == 100 ? "Charges all the way" : "Stops charging at \(l)%").font(.system(size: 12)).foregroundStyle(Look.dim)
                        HStack(spacing: 5) {
                            ForEach(charge.choices, id: \.self) { c in
                                Button {
                                    if !charge.set(c) { NSSound.beep() }
                                } label: {
                                    Text("\(c)").font(.system(size: 12, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 28)
                                        .foregroundStyle(c == l ? .black : .white).background(Capsule().fill(c == l ? .white : Look.raised))
                                        .contentShape(Capsule())
                                }.buttonStyle(.plain).accessibilityLabel("Limit charging to \(c) percent")
                            }
                        }
                    } else {
                        Text("This Mac has no charge limit").font(.system(size: 12)).foregroundStyle(Look.dim)
                    }
                    Spacer(minLength: 0)
                    HStack {
                        Text("Low Power Mode").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Pill(saving ? "Turn Off" : "Turn On") {
                            Task {
                                if await Fans.asAdmin(
                                    "/usr/bin/pmset -a lowpowermode \(saving ? 0 : 1)",
                                    "\(appName) wants to turn Low Power Mode \(saving ? "off" : "on").")
                                {
                                    saving.toggle()
                                }
                            }
                        }
                    }
                    HStack {
                        Text("Awake with lid closed").font(.system(size: 13, weight: .medium))
                        Spacer()
                        Pill(lid.on ? "Turn Off" : "Turn On") { lid.toggle() }
                    }
                    if let p = lid.problem { Text(p).font(.system(size: 12)).foregroundStyle(.orange).lineLimit(1) }
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Fans").font(.system(size: 13, weight: .semibold))
                    if fans.fans.isEmpty {
                        Text("This Mac has no fans").font(.system(size: 12)).foregroundStyle(Look.dim)
                    } else {
                        Text(fans.fans.map { "\(Int($0.now))" }.joined(separator: "  ")).font(.system(size: 30, weight: .semibold))
                            .monospacedDigit()
                        Text(fans.share.map { "Held at \(Int($0 * 100))% or faster" } ?? "Turns a minute, set by macOS").font(
                            .system(size: 12)
                        ).foregroundStyle(Look.dim)
                        Spacer(minLength: 0)
                        if Fans.installed {
                            Track(value: drag ?? fans.share ?? 0) { v, end in
                                drag = end ? nil : v
                                if end { fans.set(v < 0.03 ? nil : v) }
                            }.accessibilityLabel("Fan speed")
                            HStack {
                                Pill("Automatic") { fans.set(nil) }
                                Pill("Full Speed") { fans.set(1) }
                                Spacer()
                                Round("trash", "Remove fan helper") { fans.uninstall() }
                            }
                        } else {
                            Text(
                                "Perch can make the fans run faster, never slower than macOS wants. That and staying awake with the lid closed need a small helper and your Mac password."
                            ).font(.system(size: 12)).foregroundStyle(Look.dim).fixedSize(horizontal: false, vertical: true)
                            Pill("Install Helper") { fans.install() }
                        }
                        if let p = fans.problem { Text(p).font(.system(size: 12)).foregroundStyle(.orange).lineLimit(2) }
                    }
                }
            }
        }
        .onAppear {
            charge.refresh()
            fans.refresh()
        }.onReceive(tick) { _ in
            fans.refresh()
            saving = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
    }
}
