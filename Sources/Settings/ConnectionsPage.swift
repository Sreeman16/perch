import SwiftUI

/// Asks for a key once and keeps it in the keychain.
struct KeyField: View {
    let prompt: String, save: (String) -> Void
    @State private var text = ""
    var body: some View {
        HStack(spacing: 8) {
            SecureField("", text: $text, prompt: Text(prompt).foregroundStyle(Look.dim)).textFieldStyle(.plain).padding(.horizontal, 12)
                .frame(height: 34).background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Look.card)).onSubmit(go)
                .accessibilityLabel(prompt)
            Pill("Save", action: go)
        }
    }
    private func go() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return NSSound.beep() }
        text = ""
        save(t)
    }
}

struct ConnectionsPage: View {
    @ObservedObject private var todoist = Todoist.shared
    @ObservedObject private var obsidian = Obsidian.shared
    @ObservedObject private var sales = Sales.shared
    @ObservedObject private var sync = Sync.shared
    @AppStorage("salesGoal") private var goal = 0.0
    private func open(_ t: Tab) {
        Islands.shared.active?.open(t)
        Islands.shared.active?.island.pinned = true
    }
    var body: some View {
        Section("Tasks") {
            LabeledContent("Todoist") {
                Text(todoist.on ? "Connected" : "Off").foregroundStyle(.secondary)
                if todoist.on {
                    Button("Disconnect") { todoist.forget() }
                } else {
                    Button("Set Up") {
                        Prefs.d.set("todoist", forKey: "taskSource")
                        open(.reminders)
                    }
                }
            }
            LabeledContent("Obsidian checklist") {
                Text(obsidian.file?.lastPathComponent ?? "Off").foregroundStyle(.secondary).lineLimit(1)
                if obsidian.file != nil { Button("Remove") { obsidian.use(nil) } }
                Button("Choose Note…") { obsidian.choose() }
            }
        }
        Section("Smart home") {
            LabeledContent {
                Button("Open") { open(.house) }
            } label: {
                Text("Lights, locks and scenes")
                Text("Run through your own shortcuts, because macOS doesn’t let apps control HomeKit.")
            }
        }
        Section("Sales") {
            LabeledContent("Shops") {
                Text(sales.shops.isEmpty ? "None" : sales.shops.map(\.label).formatted()).foregroundStyle(.secondary)
                Button(sales.shops.isEmpty ? "Set Up" : "Open") { open(.sales) }
            }
            TextField("Daily goal", value: $goal, format: .number, prompt: Text("0"))
            Switch("Say when an order comes in", "showOrders", true, "Checked every 5 minutes.")
        }
        Section {
            Switch("To-dos, notes, snippets, colors and cities", "syncItems", false) { sync.update() }
            Switch("Settings", "syncSettings", false) { sync.update() }
            if let n = sync.note {
                Text(n).foregroundStyle(.orange)
            } else if let l = sync.last {
                LabeledContent("Last checked") { Text(l, style: .time) }
            }
        } header: {
            Text("Keep the same on every Mac")
        } footer: {
            Text("Kept as files in a \(appName) folder in your iCloud Drive. Keys and passwords are never included.")
        }
    }
}
