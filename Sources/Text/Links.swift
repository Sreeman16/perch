import CoreMediaIO
import SwiftUI

enum Links {
    static let junk: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "igshid", "igsh", "mc_cid", "mc_eid", "yclid", "_hsenc", "_hsmi", "ref_src", "twclid",
        "ttclid",
    ]
    /// The link without tracking parameters, or nil if there were none.
    static func clean(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("http"), !t.contains(where: \.isWhitespace), var c = URLComponents(string: t), let q = c.percentEncodedQueryItems
        else { return nil }
        let keep = q.filter { !junk.contains($0.name.lowercased()) && !$0.name.lowercased().hasPrefix("utm_") }
        guard keep.count < q.count else { return nil }
        c.percentEncodedQueryItems = keep.isEmpty ? nil : keep
        return c.string
    }
}
