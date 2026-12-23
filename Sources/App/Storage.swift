import CoreWLAN
import SwiftUI

enum Files {
    /// Perch's own folder. The tests point it somewhere else.
    static let dir: URL = {
        let u =
            ProcessInfo.processInfo.environment["PERCH_DATA"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(appName)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
}

/// A value kept in a small JSON file, written shortly after each change.
@MainActor
final class Saved<T: Codable>: ObservableObject {
    @Published var value: T { didSet { queue() } }
    private let url: URL
    private var pending: DispatchWorkItem?
    init(_ name: String, _ start: T) {
        url = Files.dir.appendingPathComponent(name + ".json")
        if let d = try? Data(contentsOf: url) {
            if let v = try? JSONDecoder().decode(T.self, from: d) {
                value = v
            } else {
                // Never overwrite a file that couldn't be read.
                try? FileManager.default.moveItem(
                    at: url, to: Files.dir.appendingPathComponent("\(name)-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
                value = start
            }
        } else {
            value = start
        }
    }
    private func queue() {
        pending?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.flush() } }
        pending = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: w)
    }
    func flush() {
        guard pending != nil else { return }
        pending?.cancel()
        pending = nil
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }
}
