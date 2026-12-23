import CoreMediaIO
import SwiftUI

struct FloatingView: View {
    @ObservedObject var media: Media
    var body: some View {
        HStack(spacing: 12) {
            Art(media: media, side: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(media.track?.title ?? "Nothing playing").font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(media.track?.artist ?? "").font(.system(size: 12)).foregroundStyle(Look.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            Transport(media: media, size: 12)
        }
        .padding(12).frame(width: 300, height: 76).foregroundStyle(.white).background(
            RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Look.card))
    }
}

/// Now Playing in a small window that stays above others.
@MainActor
enum FloatingPlayer {
    private static var panel: IslandPanel?
    static func update() {
        guard Prefs.floatingPlayer else {
            panel?.orderOut(nil)
            return
        }
        if panel == nil {
            let p = IslandPanel(
                contentRect: NSRect(x: 0, y: 0, width: 300, height: 76), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.level = .floating
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.isReleasedWhenClosed = false
            p.collectionBehavior = [.canJoinAllSpaces]
            p.appearance = NSAppearance(named: .darkAqua)
            p.contentView = FirstMouseHosting(rootView: FloatingView(media: Hub.shared.media))
            if let s = NSScreen.main?.visibleFrame { p.setFrameOrigin(NSPoint(x: s.maxX - 320, y: s.minY + 20)) }
            p.setFrameAutosaveName("PerchPlayer")
            panel = p
        }
        panel?.orderFrontRegardless()
    }
}
