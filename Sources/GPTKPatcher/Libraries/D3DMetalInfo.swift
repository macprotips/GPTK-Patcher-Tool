import Foundation

enum D3DMetalInfo {
    /// Reads the D3DMetal framework version (and its minimum macOS) from a GPTK `lib` folder.
    static func read(inLib lib: URL) -> (version: String?, minimumOS: String?) {
        let resources = lib.appendingPathComponent("external/D3DMetal.framework/Versions/A/Resources")
        var version: String?
        var minimumOS: String?
        for name in ["Info.plist", "version.plist"] {
            let plist = resources.appendingPathComponent(name)
            guard let dict = NSDictionary(contentsOf: plist) as? [String: Any] else { continue }
            if version == nil {
                let value = (dict["CFBundleShortVersionString"] as? String) ?? (dict["CFBundleVersion"] as? String)
                if let value, !value.isEmpty { version = value }
            }
            minimumOS = minimumOS ?? dict["LSMinimumSystemVersion"] as? String
        }
        return (version, minimumOS)
    }
}

enum D3DMetalVersion {
    /// Compares versions such as "4.0b2", where a release comes after its betas. Nil when either
    /// can't be read.
    static func compare(_ candidate: String, to installed: String) -> ComparisonResult? {
        func parts(_ value: String) -> (numbers: [Int], beta: Int?)? {
            guard value.range(of: #"^[0-9]+(?:\.[0-9]+)*(?:b[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
            let pieces = value.split(separator: "b")
            let numbers = pieces[0].split(separator: ".").compactMap { Int($0) }
            guard numbers.count == pieces[0].split(separator: ".").count else { return nil }
            let beta = pieces.count == 2 ? Int(pieces[1]) : nil
            guard pieces.count == 1 || beta != nil else { return nil }
            return (numbers, beta)
        }
        guard let a = parts(candidate), let b = parts(installed) else { return nil }
        for i in 0..<max(a.numbers.count, b.numbers.count) {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        switch (a.beta, b.beta) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedDescending
        case (_, nil): return .orderedAscending
        case let (x?, y?): return x == y ? .orderedSame : x < y ? .orderedAscending : .orderedDescending
        }
    }

    static func isOlder(_ candidate: String, than installed: String) -> Bool {
        compare(candidate, to: installed) == .orderedAscending
    }
}
