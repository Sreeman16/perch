import IOKit.pwr_mgt
import SwiftUI

@MainActor
final class Awake: ObservableObject {
    @Published private(set) var on = false
    private var id = IOPMAssertionID(0)
    @Published private(set) var until: Date?
    private var stopper: Timer?
    /// Stays awake for a while, then stops by itself.
    func start(minutes: Double) {
        if !on { toggle() }
        stopper?.invalidate()
        until = Date().addingTimeInterval(minutes * 60)
        stopper = Timer.scheduledTimer(withTimeInterval: minutes * 60, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if self?.on == true { self?.toggle() } }
        }
    }
    func toggle() {
        stopper?.invalidate()
        until = nil
        if on {
            IOPMAssertionRelease(id)
            on = false
        } else {
            on =
                IOPMAssertionCreateWithName(
                    kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                    "Perch is keeping this Mac awake" as CFString, &id) == kIOReturnSuccess
        }
    }
}
