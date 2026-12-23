import AVFoundation
import Carbon.HIToolbox
import OpenDirectory
import SwiftUI
import Vision

/// Compares faces with the recogniser that comes with macOS.
enum Face {
    /// Different people in our samples reached 0.76; the same person stayed above 0.89.
    static let bar: Float = 0.86
    struct Look { var print: [Float], quality: Float, eyes: Float?, yaw: Float }
    static var supported: Bool { NSClassFromString("VNCreateFaceprintRequest") is VNRequest.Type }

    static func alike(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var x: Float = 0
        var y: Float = 0
        var z: Float = 0
        for i in a.indices {
            x += a[i] * b[i]
            y += a[i] * a[i]
            z += b[i] * b[i]
        }
        return y > 0 && z > 0 ? x / (y * z).squareRoot() : 0
    }
    /// Has to be close to three of the saved looks, not just one lucky one.
    static func matches(_ p: [Float], _ saved: [[Float]], bar: Float = Face.bar) -> Bool {
        let s = saved.map { alike(p, $0) }.sorted(by: >)
        return s.count >= 3 && s[2] >= bar
    }

    /// Nil unless exactly one face is in view, so nobody can be unlocked over someone's shoulder.
    static func look(_ h: VNImageRequestHandler, printed: Bool) -> Look? {
        let marks = VNDetectFaceLandmarksRequest()
        let rate = VNDetectFaceCaptureQualityRequest()
        var all: [VNRequest] = [marks, rate]
        let pr = printed ? (NSClassFromString("VNCreateFaceprintRequest") as? VNRequest.Type)?.init() : nil
        if let pr { all.append(pr) }
        guard (try? h.perform(all)) != nil, let f = marks.results, f.count == 1, f[0].boundingBox.width > 0.12 else { return nil }
        var v: [Float] = []
        if let o = pr?.results as? [VNFaceObservation], o.count == 1, o[0].responds(to: NSSelectorFromString("faceprint")),
            let p = o[0].value(forKey: "faceprint") as? NSObject,
            p.responds(to: NSSelectorFromString("VNEntityIdentificationModelPrintData")),
            let d = p.value(forKey: "VNEntityIdentificationModelPrintData") as? Data
        {
            v = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        }
        func open(_ r: VNFaceLandmarkRegion2D?) -> Float? {
            guard let p = r?.pointsInImage(imageSize: CGSize(width: 1000, height: 1000)), p.count > 3, let a = p.map(\.x).min(),
                let b = p.map(\.x).max(), let c = p.map(\.y).min(), let d = p.map(\.y).max(), b > a
            else { return nil }
            return Float((d - c) / (b - a))
        }
        let l = open(f[0].landmarks?.leftEye)
        let r = open(f[0].landmarks?.rightEye)
        return Look(
            print: v, quality: rate.results?.first?.faceCaptureQuality ?? 0, eyes: l.flatMap { a in r.map { (a + $0) / 2 } },
            yaw: f[0].yaw?.floatValue ?? 0)
    }
}

/// Sees whether someone blinked: eyes open, clearly narrower for a moment, open again. A photo can't.
struct Blink {
    private var high: [Float] = [], shut = false, frames = 0
    private(set) var seen = false
    mutating func add(_ eyes: Float?) {
        guard let e = eyes else {
            shut = false
            frames = 0
            return
        }
        let open = high.sorted().dropFirst(high.count / 2).first ?? 0
        if high.count >= 6, e < open * 0.62 {
            shut = true
            frames += 1
            if frames > 14 {
                shut = false
                high = []
                frames = 0
            }
            return
        }
        if shut, e > open * 0.82 {
            seen = true
            shut = false
            frames = 0
        }
        high.append(e)
        if high.count > 30 { high.removeFirst() }
    }
}

/// The rule for unlocking: several matching frames, no stranger in between, and a blink.
struct Verdict {
    var blink = Blink(), hits = 0
    mutating func add(_ l: Face.Look?, _ saved: [[Float]]) -> Bool {
        guard let l else {
            hits = 0
            blink = Blink()
            return false
        }
        blink.add(l.eyes)
        if !l.print.isEmpty {
            hits = Face.matches(l.print, saved) ? hits + 1 : 0
            if hits == 0 { blink = Blink() }
        }
        return hits >= 4 && blink.seen
    }
}

/// Camera frames, looked at off the main thread. Nothing is saved.
final class Eye: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "perch.eye", qos: .userInitiated), out = AVCaptureVideoDataOutput()
    private var n = 0
    var found: (@MainActor (Face.Look?) -> Void)?
    static func camera() -> AVCaptureDevice? {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified).devices.first
    }  // never a virtual camera
    func start() -> Bool {
        guard let d = Self.camera(), let i = try? AVCaptureDeviceInput(device: d), session.canAddInput(i), session.canAddOutput(out) else {
            return false
        }
        session.sessionPreset = .vga640x480
        session.addInput(i)
        out.alwaysDiscardsLateVideoFrames = true
        out.setSampleBufferDelegate(self, queue: queue)
        session.addOutput(out)
        queue.async { self.session.startRunning() }
        return true
    }
    func stop() {
        found = nil
        queue.async { self.session.stopRunning() }
    }
    func captureOutput(_ o: AVCaptureOutput, didOutput b: CMSampleBuffer, from c: AVCaptureConnection) {
        guard let p = CMSampleBufferGetImageBuffer(b) else { return }
        n += 1
        let l = Face.look(VNImageRequestHandler(cvPixelBuffer: p), printed: n % 3 == 0)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.found?(l) } }
    }
}

@MainActor
final class FaceUnlock: ObservableObject {
    static let shared = FaceUnlock()
    enum State: Equatable { case off, ready, scanning, paused(String) }
    @Published private(set) var state = State.off
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = [], tick: Timer?
    private var eye: Eye?, lockedAt: Date?, tries = 0, typed = false, end: DispatchWorkItem?
    static let renewal: TimeInterval = 3 * 86400
    static var isSetUp: Bool { Vault.has("face") && Vault.has("unlock") }
    static var locked: Bool { ((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool) ?? false }

    func update() {
        tokens.forEach { $0.0.removeObserver($0.1) }
        tokens = []
        tick?.invalidate()
        tick = nil
        stopScan()
        state = .off
        guard Prefs.faceUnlock, Self.isSetUp, Face.supported else { return }
        state = .ready
        let d = DistributedNotificationCenter.default()
        for (n, on) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            tokens.append(
                (
                    d,
                    d.addObserver(forName: .init(n), object: nil, queue: .main) { _ in
                        MainActor.assumeIsolated { on ? FaceUnlock.shared.didLock() : FaceUnlock.shared.didUnlock() }
                    }
                ))
        }
        if UserDefaults.standard.object(forKey: "faceRenewed") == nil { UserDefaults.standard.set(Date(), forKey: "faceRenewed") }
    }
    private func didLock() {
        lockedAt = Date()
        tries = 0
        typed = false
        tick?.invalidate()
        tick = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated { FaceUnlock.shared.consider() } }
    }
    private func didUnlock() {
        if !typed {
            UserDefaults.standard.set(Date(), forKey: "faceRenewed")
            if case .paused = state { state = .ready }
        }  // a real password or Touch ID
        tick?.invalidate()
        tick = nil
        stopScan()
        lockedAt = nil
        typed = false
    }
    /// Looks only when somebody touches the Mac, at most three times for each time it is locked.
    private func consider() {
        guard state == .ready, let l = lockedAt, Date().timeIntervalSince(l) > 4, tries < 3, Self.locked,
            CGDisplayIsAsleep(CGMainDisplayID()) == 0
        else { return }
        guard CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 0.6 else { return }
        let since = UserDefaults.standard.object(forKey: "faceRenewed") as? Date ?? .distantPast
        guard Date().timeIntervalSince(since) < Self.renewal else {
            state = .paused("Unlock once with your password to keep using your face")
            return
        }
        scan()
    }
    private func scan() {
        guard Access.accessibility, AVCaptureDevice.authorizationStatus(for: .video) == .authorized, let d = Vault.get("face"),
            let saved = try? JSONDecoder().decode([[Float]].self, from: d)
        else { return }
        tries += 1
        let e = Eye()
        var v = Verdict()
        guard e.start() else { return }
        eye = e
        state = .scanning
        e.found = { [weak self] l in
            guard let self, self.state == .scanning, v.add(l, saved) else { return }
            self.stopScan()
            self.state = .ready
            self.unlock()
        }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.state == .scanning else { return }
                self.stopScan()
                self.state = .ready
            }
        }
        end = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: w)
    }
    private func stopScan() {
        end?.cancel()
        end = nil
        eye?.stop()
        eye = nil
    }

    /// Types only while the lock screen is up and its password field is protecting what is typed. It checks before every key.
    private func unlock() {
        guard let d = Vault.get("unlock"), let s = String(data: d, encoding: .utf8) else { return }
        typed = true
        let src = CGEventSource(stateID: .privateState)
        func key(_ code: CGKeyCode, _ c: Character?, _ flags: CGEventFlags = []) -> Bool {
            guard Self.locked, IsSecureEventInputEnabled() else { return false }
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { return false }
                e.flags = flags
                if let c {
                    let u = Array(String(c).utf16)
                    e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
                }
                e.setIntegerValueField(.eventSourceUserData, value: Keys.mine)
                e.post(tap: .cghidEventTap)
            }
            return true
        }
        Task { @MainActor in
            // Whatever key woke the screen may already be in the field.
            guard key(CGKeyCode(kVK_ANSI_A), nil, .maskCommand), key(CGKeyCode(kVK_Delete), nil) else {
                typed = false
                return
            }
            for c in s {
                guard key(0, c) else {
                    typed = false
                    return
                }
                try? await Task.sleep(nanoseconds: 12_000_000)
            }
            _ = key(CGKeyCode(kVK_Return), nil)
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            // One wrong password is enough to stop: more could lock the account.
            if Self.locked {
                tries = 3
                typed = false
                state = .paused("The saved password didn’t work. Set up Face Unlock again.")
            }
        }
    }

    // MARK: setting up

    /// Asks macOS whether the password is right, without putting it anywhere a program could see it.
    nonisolated static func correct(_ p: String) -> Bool {
        guard let n = try? ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeLocalNodes)),
            let r = try? n.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
        else { return false }
        return (try? r.verifyPassword(p)) != nil
    }
    func save(_ prints: [[Float]], password: String) -> Bool {
        guard let d = try? JSONEncoder().encode(prints), Vault.set("face", d), Vault.set("unlock", Data(password.utf8)) else {
            forget()
            return false
        }
        UserDefaults.standard.set(true, forKey: "faceUnlock")
        UserDefaults.standard.set(Date(), forKey: "faceRenewed")
        update()
        return true
    }
    func forget() {
        Vault.remove("face")
        Vault.remove("unlock")
        UserDefaults.standard.set(false, forKey: "faceUnlock")
        update()
    }
}

/// Collects different looks at one face, and makes sure they are all the same person.
struct Enroll {
    static let want = 24
    private(set) var prints: [[Float]] = []
    mutating func add(_ l: Face.Look?) {
        guard let l, !l.print.isEmpty, l.quality > 0.25, prints.count < Self.want else { return }
        if let f = prints.first, Face.alike(f, l.print) < 0.7 {
            prints = []
            return
        }  // someone else stepped in
        if prints.contains(where: { Face.alike($0, l.print) > 0.997 }) { return }  // nothing new in this one
        prints.append(l.print)
    }
    var done: Bool { prints.count >= Self.want }
}

struct FaceSetup: View {
    @State private var enroll = Enroll()
    @State private var eye: Eye?
    @State private var password = ""
    @State private var message: String?
    @State private var busy = false
    let close: () -> Void
    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous).fill(.black)
                if let e = eye { EyeView(session: e.session).clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous)) }
            }
            .frame(width: 320, height: 240)
            Text(enroll.done ? "Now your Mac password" : "Look at the camera").font(.system(size: 20, weight: .semibold))
            Text(
                enroll.done
                    ? "It’s kept in your keychain on this Mac and typed only at the lock screen."
                    : "Turn your head slowly to each side, then up and down."
            ).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if enroll.done {
                SecureField("Mac password", text: $password).textFieldStyle(.roundedBorder).frame(width: 260).onSubmit(finish)
                HStack {
                    Button("Cancel", action: close)
                    Button("Turn On", action: finish).keyboardShortcut(.defaultAction).disabled(password.isEmpty || busy)
                }
            } else {
                ProgressView(value: Double(enroll.prints.count), total: Double(Enroll.want)).frame(width: 260)
                Button("Cancel", action: close)
            }
            if let m = message { Text(m).foregroundStyle(.red).multilineTextAlignment(.center) }
            Text("Less secure than Touch ID. A blink is needed, so a photo won’t do, but a good video of you or a close relative might.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(28).frame(width: 440)
        .onAppear(perform: begin).onDisappear {
            eye?.stop()
            eye = nil
        }
    }
    private func begin() {
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard ok else {
                        message = "Allow the camera for \(appName) in System Settings, then try again."
                        return
                    }
                    let e = Eye()
                    e.found = { l in
                        enroll.add(l)
                        if enroll.done {
                            eye?.stop()
                            eye = nil
                        }
                    }
                    if e.start() { eye = e } else { message = "The camera isn’t available." }
                }
            }
        }
    }
    private func finish() {
        guard !busy, !password.isEmpty else { return }
        busy = true
        let p = password
        password = ""
        Task { @MainActor in
            let ok = await Task.detached { FaceUnlock.correct(p) }.value
            busy = false
            guard ok else {
                message = "That isn’t the password for this Mac."
                return
            }
            guard FaceUnlock.shared.save(enroll.prints, password: p) else {
                message = "The keychain didn’t accept it."
                return
            }
            if !Access.accessibility { Access.askAccessibility() }
            close()
        }
    }
    private static var window: NSWindow?
    static func show() {
        window?.close()
        let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Face Unlock"
        w.isReleasedWhenClosed = false
        w.sharingType = .none
        w.contentViewController = NSHostingController(rootView: FaceSetup { w.close() })
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }
}

private struct EyeView: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        let l = AVCaptureVideoPreviewLayer(session: session)
        l.videoGravity = .resizeAspectFill
        l.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        if let c = l.connection, c.isVideoMirroringSupported {
            c.automaticallyAdjustsVideoMirroring = false
            c.isVideoMirrored = true
        }
        v.layer?.addSublayer(l)
        return v
    }
    func updateNSView(_ v: NSView, context: Context) { v.layer?.sublayers?.first?.frame = v.bounds }
}
