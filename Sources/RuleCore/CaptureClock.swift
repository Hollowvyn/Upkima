import Foundation

extension Rule.CaptureKind {
    private var marker: String { self == .screenshot ? "screenshot" : "screen-recording" }
    private var nativePrefix: String { self == .screenshot ? "Screenshot " : "Screen Recording " }
    private var allowedExtensions: Set<String> {
        self == .screenshot ? ["png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "pdf"] : ["mov", "mp4", "m4v"]
    }

    package func accepts(_ name: String) -> Bool {
        allowedExtensions.contains((name as NSString).pathExtension.lowercased()) &&
        (name.hasPrefix(nativePrefix) || isCanonical(name))
    }

    package func isCanonical(_ name: String) -> Bool {
        let stem = (name as NSString).deletingPathExtension
        let pattern = #"^\d{4}-\d{2}-\d{2}_\d{6}_"# + marker + #"(?:_(?:0[2-9]|[1-9][0-9]+))?$"#
        return stem.range(of: pattern, options: .regularExpression) != nil
    }

    // A copied old capture may retain its original creation date. Require
    // agreeing name, birth time and arrival in this directory.
    package func capturedAt(_ name: String, file: Snapshot, now: Date) -> Date? {
        guard accepts(name), let arrival = file.arrivalDate, arrival <= now,
              file.creationDate <= now, abs(arrival.timeIntervalSince(file.creationDate)) <= 300 else { return nil }
        let stem = (name as NSString).deletingPathExtension
            .replacingOccurrences(of: "\u{202F}", with: " ")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        let wholeSecond = Date(timeIntervalSince1970: floor(file.creationDate.timeIntervalSince1970))
        for offset in [0, -1, 1, -2, 2] {
            let date = wholeSecond.addingTimeInterval(Double(offset))
            guard date <= now else { continue }
            let parts = Self.parts(date)
            let time = String(format: "%02d.%02d.%02d", parts.hour, parts.minute, parts.second)
            let twelveHour = (parts.hour + 11) % 12 + 1
            let period = parts.hour < 12 ? "AM" : "PM"
            let twelve = String(format: "%d.%02d.%02d %@", twelveHour, parts.minute, parts.second, period)
            let native = nativePrefix + parts.day + " at "
            let canonical = canonicalStem(date)
            if matchesNativeStem(stem, expected: native + time) || matchesNativeStem(stem, expected: native + twelve) || stem == canonical ||
                (isCanonical(name) && stem.hasPrefix(canonical + "_")) {
                return date
            }
        }
        return nil
    }

    private func matchesNativeStem(_ stem: String, expected: String) -> Bool {
        if stem == expected { return true }
        guard stem.hasPrefix(expected) else { return false }
        let suffix = String(stem.dropFirst(expected.count))
        // Duplicate native names can carry a counter. The date still has
        // to agree with the file's local creation evidence.
        return suffix.range(of: #"^ (?:[2-9]|[1-9][0-9]+|\([1-9][0-9]*\))$"#, options: .regularExpression) != nil
    }

    package func canonicalName(_ name: String, at date: Date, collision: Int = 1) -> String {
        let suffix = collision == 1 ? "" : String(format: "_%02d", collision)
        return canonicalStem(date) + suffix + "." + (name as NSString).pathExtension
    }

    private func canonicalStem(_ date: Date) -> String {
        let p = Self.parts(date)
        return p.day + String(format: "_%02d%02d%02d_", p.hour, p.minute, p.second) + marker
    }

    private static func parts(_ date: Date) -> (day: String, hour: Int, minute: Int, second: Int) {
        let p = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        return (String(format: "%04d-%02d-%02d", p.year ?? 0, p.month ?? 0, p.day ?? 0),
                p.hour ?? 0, p.minute ?? 0, p.second ?? 0)
    }
}

extension Rule {
    package var needsArrivalEvidence: Bool {
        dateFolders?.source == .arrival || conditions?.ageBasis == .arrival || captureKind != nil || additionalConditions?.contains(where: \.usesArrival) == true
    }

    var needsClockEvidence: Bool {
        captureKind != nil || (conditions?.age != nil && conditions?.age != .any && conditions?.ageBasis == .arrival)
    }

    package func clock(for name: String, file: Snapshot, now: Date) -> Date? {
        if let captureKind {
            guard let capture = captureKind.capturedAt(name, file: file, now: now) else { return nil }
            if conditions?.ageBasis == .capture { return capture }
        }
        return clock(conditions?.ageBasis ?? .modified, for: name, file: file, now: now)
    }

    func clock(_ basis: Conditions.AgeBasis, for name: String, file: Snapshot, now: Date) -> Date? {
        switch basis {
        case .modified: return file.modificationDate
        case .arrival:
            guard let added = file.arrivalDate, added >= file.creationDate.addingTimeInterval(-2), added <= now else { return nil }
            return added
        case .capture: return captureKind?.capturedAt(name, file: file, now: now)
        case .archiveTransfer: return nil
        }
    }
}
