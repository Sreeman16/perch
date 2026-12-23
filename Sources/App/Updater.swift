import Cocoa
import CryptoKit
import Security

/// Updates for apps that aren't in the App Store.
///
/// Info.plist's `UpdateFeed` points at a small JSON file: {"version": "1.2", "url": "https://…/App.zip", "notes": "…"}.
/// Without it, updating is off and nothing is ever requested. A download is only installed if it is the same app,
/// signed by the same developer as the one running, and newer.
struct Release: Codable, Equatable {
    var version: String
    var url: URL
    var notes: String?
}

enum UpdateError: LocalizedError {
    case insecure, badFeed, download, unpack, notTrusted, notNewer
    var errorDescription: String? {
        switch self {
        case .insecure: return "The update address isn’t secure."
        case .badFeed: return "The update information couldn’t be read."
        case .download: return "The update couldn’t be downloaded."
        case .unpack: return "The download is damaged."
        case .notTrusted: return "The download wasn’t signed by this app’s developer, so it wasn’t installed."
        case .notNewer: return "The download isn’t newer than the version you have."
        }
    }
}

enum UpdateCore {
    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// https only. Plain http is allowed from this Mac itself, for testing.
    static func isSecure(_ u: URL) -> Bool {
        u.scheme == "https" || (u.scheme == "http" && ["localhost", "127.0.0.1"].contains(u.host ?? ""))
    }

    static func fetch(_ feed: URL) async throws -> Release {
        guard isSecure(feed) else { throw UpdateError.insecure }
        let (data, resp) = try await URLSession.shared.data(
            for: URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
        guard (resp as? HTTPURLResponse)?.statusCode == 200, let r = try? JSONDecoder().decode(Release.self, from: data) else {
            throw UpdateError.badFeed
        }
        guard isSecure(r.url) else { throw UpdateError.insecure }
        return r
    }

    private static func code(_ app: URL) -> SecStaticCode? {
        var c: SecStaticCode?
        return SecStaticCodeCreateWithPath(app as CFURL, [], &c) == errSecSuccess ? c : nil
    }

    /// "The same app from the same developer", or nil if the app has no signature that names a developer.
    static func requirement(for app: URL) -> SecRequirement? {
        var info: CFDictionary?
        guard let c = code(app), SecCodeCopySigningInformation(c, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let d = info as? [CFString: Any], let id = d[kSecCodeInfoIdentifier] as? String, plain(id)
        else { return nil }
        let signer: String
        if let team = d[kSecCodeInfoTeamIdentifier] as? String, plain(team) {
            signer = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        } else if let leaf = (d[kSecCodeInfoCertificates] as? [SecCertificate])?.first {
            // Signed with Perch's own certificate: only that exact certificate will do.
            let print = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data).map { String(format: "%02x", $0) }.joined()
            signer = "certificate leaf = H\"\(print)\""
        } else {
            return nil
        }
        var r: SecRequirement?
        return SecRequirementCreateWithString("identifier \"\(id)\" and \(signer)" as CFString, [], &r) == errSecSuccess ? r : nil
    }
    private static func plain(_ s: String) -> Bool {
        s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }

    static func version(of app: URL) -> String? {
        (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")))?["CFBundleShortVersionString"] as? String
    }

    static func check(_ new: URL, against current: URL) throws {
        guard let req = requirement(for: current), let c = code(new),
            SecStaticCodeCheckValidity(
                c, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode), req) == errSecSuccess
        else { throw UpdateError.notTrusted }
        guard let a = version(of: new), let b = version(of: current), isNewer(a, than: b) else { throw UpdateError.notNewer }
    }

    /// Downloads, checks and swaps in the new app. The old one stays in place unless every step succeeds.
    static func install(_ r: Release, over current: URL) async throws {
        guard isSecure(r.url) else { throw UpdateError.insecure }
        let fm = FileManager.default
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: current, create: true)
        defer { try? fm.removeItem(at: work) }
        let (file, resp) = try await URLSession.shared.download(from: r.url)
        defer { try? fm.removeItem(at: file) }
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.download }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", file.path, work.path]
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0,
            let app = try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" })
        else { throw UpdateError.unpack }
        try check(app, against: current)
        _ = try fm.replaceItemAt(current, withItemAt: app)
    }
}

@MainActor
enum Updater {
    static let feed: URL? = (Bundle.main.object(forInfoDictionaryKey: "UpdateFeed") as? String).flatMap {
        $0.isEmpty ? nil : URL(string: $0)
    }
    static var isConfigured: Bool { feed != nil }
    private static var timer: Timer?
    private static var busy = false
    private static var automatic: Bool { (UserDefaults.standard.object(forKey: "autoUpdate") as? Bool) ?? true }

    /// Checks once a day.
    static func start() {
        guard isConfigured else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in MainActor.assumeIsolated { daily() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { MainActor.assumeIsolated { daily() } }
    }
    private static func daily() {
        guard automatic, Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "updateChecked") > 86_400 else { return }
        check(quiet: true)
    }

    static func check(quiet: Bool) {
        guard let feed, !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let r = try await UpdateCore.fetch(feed)
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updateChecked")
                let mine = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
                guard UpdateCore.isNewer(r.version, than: mine) else {
                    if !quiet { showAlert("\(appName) is up to date", "You have version \(mine).") }
                    return
                }
                NSApp.activate(ignoringOtherApps: true)
                let a = NSAlert()
                a.messageText = "\(appName) \(r.version) is available"
                a.informativeText = r.notes ?? "You have version \(mine)."
                a.addButton(withTitle: "Install and Restart")
                a.addButton(withTitle: "Later")
                guard a.runModal() == .alertFirstButtonReturn else { return }
                try await UpdateCore.install(r, over: Bundle.main.bundleURL)
                relaunch()
            } catch { if !quiet { showAlert("The update didn’t work", error.localizedDescription) } }
        }
    }

    private static func relaunch() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }
}
