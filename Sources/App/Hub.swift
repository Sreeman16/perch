import SwiftUI

/// Everything the notch can show, shared by every display.
@MainActor
final class Hub {
    static var pasteboard = NSPasteboard.general  // the tests use a private one
    static let shared = Hub()
    let media = Media(), sound = Sound(), timer = Countdown(), battery = Battery(), awake = Awake()
    let lyrics = Lyrics(), pomodoro = Pomodoro(), ambience = Ambience(), reminders = Reminders(), usage = Usage(), stocks = Stocks()
    let terminal = Terminal(), devices = Devices(), screenTime = ScreenTime(), watchers = Watchers()
    let todos = Saved("todos", [Todo]()), notes = Saved("notes", [Note(text: "")]), snippets = Saved("snippets", [Snippet]()),
        colors = Saved("colors", [String]())
    let pinned = Saved("pinned", [String]()), launcher = Saved("launcher", [String]()), script = Saved("script", "")
    let clips = Clips(Hub.pasteboard), tray = Tray(), load = Load(), agenda = Agenda(), weather = Weather()
}
