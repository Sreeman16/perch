import CoreWLAN
import SwiftUI

struct ActionError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

/// Running other programs.
enum Shell {
    @discardableResult
    static func run(_ path: String, _ args: [String], input: String? = nil) async -> (code: Int32, out: String) {
        await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                let o = Pipe()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                p.standardOutput = o
                p.standardError = FileHandle.nullDevice
                if let s = input {
                    let i = Pipe()
                    p.standardInput = i
                    i.fileHandleForWriting.write(Data(s.utf8))
                    try? i.fileHandleForWriting.close()
                } else {
                    p.standardInput = FileHandle.nullDevice
                }
                guard (try? p.run()) != nil else { return c.resume(returning: (-1, "")) }
                let d = o.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                c.resume(returning: (p.terminationStatus, String(decoding: d, as: UTF8.self)))
            }
        }
    }
}
