// Forel - A native macOS file-automation app
// Copyright (C) 2026  Lab421
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.

// Modified for Folder Rules, 2026-12-19. Adapt Forel's relative-calendar
// conditions to schedule state changes for previously settled files.

import Foundation

extension Snapshot {
    var modificationDate: Date {
        Date(timeIntervalSince1970: TimeInterval(modified[0]) + TimeInterval(modified[1]) / 1_000_000_000)
    }
}

/// Only files in scope for a relative date or keep-newest rule need this
/// state. The reconciliation pulse also covers sleep, clock and zone changes.
struct TimeEvaluation: Sendable {
    private struct State: Sendable {
        var matching = Set<UUID>()
        var next: Date?
        var ranked = false

        mutating func schedule(_ time: Date) {
            next = min(next ?? time, time)
        }
    }

    private let rules: [Rule]
    let ranking: Bool
    private var states: [String: State] = [:]
    private var previous: Date?
    private var calendar = Calendar.current

    init(_ rules: [Rule]) {
        self.rules = rules.filter { $0.enabled && ($0.keepNewest != nil || ($0.conditions?.age ?? .any) != .any) }
        ranking = self.rules.contains { $0.keepNewest != nil }
    }

    /// A future threshold or a later arrival can still affect this file. It
    /// must not become part of the original baseline on a clean relaunch.
    func awaitsChange(_ name: String) -> Bool {
        guard let state = states[name] else { return false }
        return state.next != nil || state.ranked
    }

    /// A growing file can change size class before it settles. Use just its
    /// name to decide whether it could influence a keep-newest group.
    func canRank(_ name: String) -> Bool {
        guard ranking else { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return rules.contains {
            $0.keepNewest != nil && $0.acceptsExtension(ext) &&
                ($0.conditions ?? Conditions()).matchesName(name, text: $0.contains)
        }
    }

    mutating func ready(_ newlySettled: Set<String>, among delivered: [String: Snapshot], now: Date) -> Set<String> {
        guard !rules.isEmpty else { return newlySettled }
        let current = Calendar.current
        let clockChanged = current != calendar || now < (previous ?? now)
        calendar = current
        previous = now
        var changed = newlySettled
        for (name, prior) in states {
            guard let file = delivered[name] else { states[name] = nil; continue }
            guard !newlySettled.contains(name), clockChanged || (prior.next.map { now >= $0 } ?? false) else { continue }
            let updated = evaluate(name, file, now: now)
            if prior.matching != updated?.matching { changed.insert(name) }
            states[name] = updated
        }
        for name in newlySettled {
            if let file = delivered[name] { states[name] = evaluate(name, file, now: now) }
        }
        return changed
    }

    private func evaluate(_ name: String, _ file: Snapshot, now: Date) -> State? {
        let ext = (name as NSString).pathExtension.lowercased()
        let modified = file.modificationDate
        var applicable = false
        var state = State()
        for rule in rules where rule.acceptsExtension(ext) {
            let filter = rule.conditions ?? Conditions()
            guard filter.matchesName(name, text: rule.contains) else { continue }
            var metadata = filter
            metadata.age = .any
            guard metadata.matchesFile(name: name, size: file.size, modified: modified, now: now) else { continue }
            applicable = true
            if rule.keepNewest != nil { state.ranked = true }
            guard filter.age != .any, let days = Int(filter.days), (1...36500).contains(days) else { continue }
            let matches = filter.matchesFile(name: name, size: file.size, modified: modified, now: now)
            if matches { state.matching.insert(rule.id) }
            if filter.age == .within && modified > now {
                state.schedule(modified)
            } else if (filter.age == .older && !matches) || (filter.age == .within && matches) {
                // Older-than is strict and within-last is inclusive. At the
                // exact boundary we keep the deadline until the match flips.
                if let cutoff = calendar.date(byAdding: .day, value: days, to: modified) {
                    state.schedule(cutoff)
                }
            }
        }
        return applicable ? state : nil
    }
}
