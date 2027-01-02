import Foundation

package struct PolicyError: LocalizedError, Sendable {
    package let errorDescription: String?
    package init(_ message: String) { errorDescription = message }
}

/// Portable rule labels. A document never grants filesystem authority.
package struct PolicyDocument: Sendable {
    package let configuration: Configuration
    package let updatesSpecified: Bool
    package static let version = 1

    package init(_ configuration: Configuration, updatesSpecified: Bool = true) {
        self.configuration = configuration
        self.updatesSpecified = updatesSpecified
    }

    package static func decode(_ data: Data) throws -> Self {
        guard data.count <= Backup.maximumBytes else { throw PolicyError("The policy exceeds 8 MB.") }
        let raw: [String: Any]
        if let first = data.first(where: { ![9, 10, 13, 32].contains($0) }), first == 123 {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw PolicyError("Expected a configuration mapping.")
            }
            if object["configuration"] != nil && object["version"] != nil {
                return Self(try Backup.decode(data).configuration)
            }
            raw = object
        } else {
            raw = try PolicyYAML.decode(data)
        }
        try keys(raw, allowed: ["policyVersion", "checkUpdates", "folders", "protectedDirectories"], label: "policy")
        guard let version = raw["policyVersion"], try typed(version, as: Int.self) == Self.version else {
            throw PolicyError("Expected policyVersion: 1.")
        }
        guard let rawFolders = raw["folders"] as? [[String: Any]] else {
            throw PolicyError("'folders' must be a list of folder mappings.")
        }
        var configuration = Configuration()
        if let protections = raw["protectedDirectories"] {
            configuration.protectedDirectoryPaths = try typed(protections, as: [String].self)
        }
        if let updates = raw["checkUpdates"] { configuration.checkUpdates = try typed(updates, as: Bool.self) }
        for folder in rawFolders { configuration.folders.append(try decodeFolder(folder)) }
        return Self(configuration, updatesSpecified: raw["checkUpdates"] != nil)
    }

    /// Keeps identifiers and ordering. Selection stamps are omitted; paths
    /// below the optional root are emitted as portable relative paths.
    package func encode(relativeTo root: String? = nil) throws -> Data {
        var raw = try Self.object(configuration.rulesExportConfiguration())
        if let paths = raw["protectedDirectories"] as? [String] {
            raw["protectedDirectories"] = paths.map { Self.relative($0, to: root) }
        }
        raw["policyVersion"] = Self.version
        if !updatesSpecified { raw["checkUpdates"] = nil }
        var folders = raw["folders"] as? [[String: Any]] ?? []
        for index in folders.indices {
            folders[index]["selection"] = nil
            if let path = folders[index]["path"] as? String { folders[index]["path"] = Self.relative(path, to: root) }
            if var rules = folders[index]["rules"] as? [[String: Any]] {
                for j in rules.indices {
                    if let destination = rules[j]["externalDestination"] as? [String: Any], let path = destination["path"] as? String {
                        rules[j]["externalDestination"] = ["path": Self.relative(path, to: root)]
                    }
                }
                folders[index]["rules"] = rules
            }
        }
        raw["folders"] = folders
        return try PolicyYAML.encode(raw)
    }

    /// Pure validation before any file inspection. Validate the selected paths
    /// again before committing a merged configuration.
    package func resolved(root: String?, protectedPath: String) throws -> Configuration {
        var resolved = configuration.rulesExportConfiguration()
        resolved.protectedDirectoryPaths = try resolved.protectedDirectoryPaths.map { try Self.resolve($0, root: root) }
        for i in resolved.folders.indices {
            resolved.folders[i].path = try Self.resolve(resolved.folders[i].path, root: root)
            resolved.folders[i].selection = nil
            for j in resolved.folders[i].rules.indices {
                if let destination = resolved.folders[i].rules[j].externalDestination {
                    let path = try Self.resolve(destination.path, root: root)
                    resolved.folders[i].rules[j].externalDestination = Destination(path: path, stamp: Self.placeholder)
                }
            }
        }
        try Self.validate(resolved, protectedPath: protectedPath)
        try resolved.validateProtectedLocations(replacing: Configuration())
        return resolved
    }

    package static func validate(_ configuration: Configuration, protectedPath: String) throws {
        var ids = Set<UUID>()
        var ruleIDs = Set<UUID>()
        for folder in configuration.folders {
            guard Engine.validDirectoryPath(folder.path), folder.path != "/" else {
                throw PolicyError("Choose a specific absolute source folder: \(folder.path).")
            }
            guard ids.insert(folder.id).inserted else { throw PolicyError("Duplicate folder id \(folder.id).") }
            for rule in folder.rules {
                guard ruleIDs.insert(rule.id).inserted else { throw PolicyError("Duplicate rule id \(rule.id).") }
                do { try Engine.validate(rule) }
                catch { throw PolicyError("\(folder.path) / \(rule.name): \(error.localizedDescription)") }
            }
            if folder.watching && !folder.rules.contains(where: { $0.enabled && $0.ignore != true }) {
                throw PolicyError("Watching requires an enabled action in \(folder.path).")
            }
        }
        try configuration.validateRoutes(protectedPath: protectedPath)
    }

    private static let placeholder = FolderStamp(inode: 0, seconds: 0, nanos: 0)

    private static func decodeFolder(_ map: [String: Any]) throws -> WatchedFolder {
        try keys(map, allowed: ["id", "path", "watching", "includeExisting", "recursionDepth", "rules", "archiveRetentionDays"], label: "folder")
        var data = map
        data["watching"] = map["watching"] ?? false
        guard let rawRules = map["rules"] as? [[String: Any]] else { throw PolicyError("Each folder requires a 'rules' list.") }
        data["rules"] = try rawRules.map(decodeRule)
        return try typed(data, as: WatchedFolder.self)
    }

    private static func decodeRule(_ map: [String: Any]) throws -> [String: Any] {
        try keys(map, allowed: ["id", "name", "extensions", "contains", "destination", "prefix", "enabled",
                                "documentMatch", "orderedActions", "keepNewest", "ignore", "trash", "conditions", "additionalConditions", "filenamePattern", "renamePattern", "conflictPolicy", "externalDestination",
                                "needsDestination", "captureKind", "renameInPlace", "dateFolders", "datedArchive"], label: "rule")
        var data = map
        data["extensions"] = map["extensions"] ?? []
        data["contains"] = map["contains"] ?? ""
        data["destination"] = map["destination"] ?? ""
        data["prefix"] = map["prefix"] ?? ""
        data["enabled"] = map["enabled"] ?? true
        if let document = map["documentMatch"] as? [String: Any] {
            try keys(document, allowed: ["term", "negative", "fields"], label: "document match")
        }
        if let actions = map["orderedActions"] as? [[String: Any]] {
            for action in actions { try keys(action, allowed: ["kind", "value"], label: "action") }
        }
        if let route = map["dateFolders"] as? [String: Any] {
            try keys(route, allowed: ["source", "layout"], label: "date folders")
        }
        if let filters = map["conditions"] as? [String: Any] {
            data["conditions"] = try decodeOptions(filters)
        }
        if let rows = map["additionalConditions"] as? [[String: Any]] {
            data["additionalConditions"] = try decodeRows(rows, depth: 0)
        }
        if let raw = map["externalDestination"] as? [String: Any] {
            try keys(raw, allowed: ["path"], label: "externalDestination")
            guard let path = raw["path"] as? String else { throw PolicyError("An external destination requires a path.") }
            data["externalDestination"] = try object(Destination(path: path, stamp: placeholder))
        }
        return data
    }

    private static func decodeRows(_ rows: [[String: Any]], depth: Int) throws -> [[String: Any]] {
        guard depth <= RuleCondition.maximumDepth else { throw PolicyError("Condition groups exceed four levels.") }
        return try rows.map { row in
            try keys(row, allowed: ["id", "field", "text", "options", "negated", "match", "children", "date"], label: "condition row")
            if let date = row["date"] as? [String: Any] {
                try keys(date, allowed: ["source", "comparison", "value"], label: "date comparison")
            }
            var result = row
            result["text"] = row["text"] ?? ""
            if let options = row["options"] as? [String: Any] {
                result["options"] = try decodeOptions(options)
            } else if row["options"] == nil {
                result["options"] = try object(Conditions())
            }
            if let children = row["children"] as? [[String: Any]] {
                result["children"] = try decodeRows(children, depth: depth + 1)
            }
            return result
        }
    }

    private static func decodeOptions(_ filters: [String: Any]) throws -> [String: Any] {
        var defaults = try object(Conditions())
        try keys(filters, allowed: Set(defaults.keys).union(["ageBasis"]), label: "conditions")
        for (key, value) in filters { defaults[key] = value }
        return defaults
    }

    private static func keys(_ values: [String: Any], allowed: Set<String>, label: String) throws {
        let unknown = Set(values.keys).subtracting(allowed).sorted()
        guard unknown.isEmpty else { throw PolicyError("Unknown \(label) key(s): \(unknown.joined(separator: ", ")).") }
    }

    package static func normalized(_ path: String) -> String {
        let clean = "/" + path.split(separator: "/").joined(separator: "/")
        return clean.hasPrefix("/tmp/") || clean.hasPrefix("/var/") ? "/private" + clean : clean
    }

    private static func resolve(_ label: String, root: String?) throws -> String {
        let path: String
        if label.hasPrefix("/") { path = label }
        else {
            guard let root, root.hasPrefix("/"), !label.hasPrefix("~"), !label.isEmpty else {
                throw PolicyError("Relative path '\(label)' requires an absolute --root. Use paths relative to that root.")
            }
            path = root + "/" + label
        }
        guard Engine.validDirectoryPath(path) else { throw PolicyError("Invalid folder path: \(path).") }
        return normalized(path)
    }

    private static func relative(_ path: String, to root: String?) -> String {
        guard let root else { return path }
        let prefix = normalized(root) + "/"
        let absolute = normalized(path)
        guard absolute.hasPrefix(prefix) else { return path }
        return String(absolute.dropFirst(prefix.count))
    }

    private static func typed<T: Decodable>(_ value: Any, as type: T.Type) throws -> T {
        do {
            let bytes = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
            return try JSONDecoder().decode(type, from: bytes)
        } catch let DecodingError.keyNotFound(key, context) {
            throw PolicyError("Missing required key '\(key.stringValue)' at \(location(context.codingPath)).")
        } catch let DecodingError.typeMismatch(_, context) {
            throw PolicyError("Invalid value at \(location(context.codingPath)): \(context.debugDescription)")
        } catch let DecodingError.dataCorrupted(context) {
            throw PolicyError("Invalid value at \(location(context.codingPath)): \(context.debugDescription)")
        } catch {
            throw PolicyError("Could not decode policy: \(error.localizedDescription)")
        }
    }

    private static func location(_ path: [any CodingKey]) -> String {
        let result = path.map(\.stringValue).joined(separator: ".")
        return result.isEmpty ? "policy" : result
    }

    private static func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        let data = try JSONEncoder().encode(value)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PolicyError("Expected a configuration mapping.")
        }
        return result
    }
}
