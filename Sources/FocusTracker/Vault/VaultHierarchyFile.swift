import Foundation
import Yams

enum VaultHierarchyError: Error, Equatable, Sendable {
    case unsupportedVersion(Int)
    case unexpectedField(String)
    case duplicateField(String)
    case invalidField(String)
    case duplicateID(UUID)
    case duplicateLegacyProjectName(String)
    case missingSpace(projectID: UUID, spaceID: UUID)
    case invalidLocation(String)
    case staleHierarchy
    case incompleteTaskInventory([String])
    case staleTaskInventory
}

struct VaultHierarchySnapshot: Sendable {
    let hierarchy: VaultHierarchy
    fileprivate let source: VaultHierarchyFile.Revision
}

/// The catalog is a direct non-Markdown child of Tasks, outside the legacy
/// task scan. One atomic replacement publishes Spaces and Projects together.
struct VaultHierarchyFile {
    static let fileName = "focus-hierarchy.yaml"

    struct Revision: Equatable, Sendable {
        let target: URL
        let directoryDevice: dev_t
        let directoryInode: ino_t
        let bytes: Data?
    }

    private struct Document: Codable {
        let version: Int
        let spaces: [SpaceRecord]
        let projects: [ProjectRecord]
        let placements: [TaskPlacementRecord]?
        let rootOrder: [UUID]?
    }

    let tasksDirectory: URL

    var url: URL { tasksDirectory.appendingPathComponent(Self.fileName, isDirectory: false) }

    func load() throws -> VaultHierarchySnapshot {
        let source = try revision()
        guard let bytes = source.bytes else {
            return VaultHierarchySnapshot(hierarchy: VaultHierarchy(), source: source)
        }
        guard let text = String(data: bytes, encoding: .utf8) else {
            throw VaultHierarchyError.invalidField("catalog")
        }
        let root = try Self.parse(text)
        let fields = try Self.fields(in: root, context: "catalog")
        guard let versionNode = fields["version"], versionNode.tag.rawValue == Tag.Name.int.rawValue, let version = versionNode.int else {
            throw VaultHierarchyError.invalidField("version")
        }
        guard version == 1 else { throw VaultHierarchyError.unsupportedVersion(version) }
        try Self.check(fields, allowed: ["version": .int, "spaces": .seq, "projects": .seq, "placements": .seq, "rootOrder": .seq])
        try Self.checkRecords(fields["spaces"], key: "spaces", allowed: ["id": .str, "name": .str, "icon": .str])
        try Self.checkRecords(
            fields["projects"], key: "projects",
            allowed: ["id": .str, "name": .str, "spaceID": .str, "legacyProjectName": .str])
        if let placements = fields["placements"] {
            try Self.checkRecords(placements, key: "placements",
                                  allowed: ["taskID": .str, "projectID": .str, "spaceID": .str])
        }
        if let rootOrder = fields["rootOrder"], case .sequence(let entries) = rootOrder {
            guard entries.allSatisfy({ $0.tag.rawValue == Tag.Name.str.rawValue && $0.string.flatMap(UUID.init(uuidString:)) != nil })
            else { throw VaultHierarchyError.invalidField("rootOrder") }
        }
        let document = try YAMLDecoder().decode(Document.self, from: root)
        let hierarchy = VaultHierarchy(spaces: document.spaces, projects: document.projects,
                                       placements: document.placements ?? [], rootOrder: document.rootOrder ?? [])
        try Self.validate(hierarchy)
        return VaultHierarchySnapshot(hierarchy: hierarchy, source: source)
    }

    func save(
        _ hierarchy: VaultHierarchy, replacing snapshot: VaultHierarchySnapshot, using writer: AtomicFileWriter,
        checkingSource: () throws -> Void
    ) throws -> VaultHierarchySnapshot? {
        try Self.validate(hierarchy)
        let bytes = try Self.encode(hierarchy)
        try verify(snapshot)
        // Compare canonical encodings to preserve original bytes on a no-op,
        // including an absent catalog and externally formatted YAML.
        guard try bytes != Self.encode(snapshot.hierarchy) else { return nil }
        do {
            try writer.write(bytes, to: url, createOnly: snapshot.source.bytes == nil) {
                try verify(snapshot)
                try checkingSource()
            }
        } catch AtomicFileWriterError.destinationExists {
            throw VaultHierarchyError.staleHierarchy
        }
        let source = Revision(target: snapshot.source.target, directoryDevice: snapshot.source.directoryDevice,
                              directoryInode: snapshot.source.directoryInode, bytes: bytes)
        return VaultHierarchySnapshot(hierarchy: hierarchy, source: source)
    }

    func verify(_ snapshot: VaultHierarchySnapshot) throws {
        guard snapshot.source == (try? revision()) else { throw VaultHierarchyError.staleHierarchy }
    }

    private func revision() throws -> Revision {
        // A trailing slash would dereference a directory symlink in lstat.
        let directory = tasksDirectory.path
        var status = stat()
        guard Darwin.lstat(directory, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
            throw VaultHierarchyError.invalidLocation(directory)
        }
        let bytes = try readFile()
        return Revision(target: url.standardizedFileURL, directoryDevice: status.st_dev,
                        directoryInode: status.st_ino, bytes: bytes)
    }

    private func readFile() throws -> Data? {
        let path = url.path(percentEncoded: false)
        let fd = Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var status = stat()
        guard Darwin.fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            throw VaultHierarchyError.invalidLocation(path)
        }
        return try handle.readToEnd() ?? Data()
    }

    private static func encode(_ hierarchy: VaultHierarchy) throws -> Data {
        let encoder = YAMLEncoder()
        encoder.options.sortKeys = true
        encoder.options.newLineScalarStyle = .doubleQuoted
        let document = Document(version: 1, spaces: hierarchy.spaces, projects: hierarchy.projects,
                                placements: hierarchy.placements.isEmpty ? nil : hierarchy.placements,
                                rootOrder: hierarchy.rootOrder.isEmpty ? nil : hierarchy.rootOrder)
        return try Data(encoder.encode(document).utf8)
    }

    private static func parse(_ text: String) throws -> Node {
        do {
            guard let root = try Yams.compose(yaml: text) else {
                throw VaultHierarchyError.invalidField("catalog")
            }
            return root
        } catch YamlError.duplicatedKeysInMapping(let duplicates, _) {
            let first = duplicates.keys.compactMap(\.string).sorted().first
            throw VaultHierarchyError.duplicateField(first ?? "catalog")
        }
    }

    // Validate the parser's raw pairs before Codable can collapse duplicate keys
    // or ignore unfamiliar fields.
    private static func fields(in node: Node, context: String) throws -> [String: Node] {
        guard case .mapping(let mapping) = node, node.tag.rawValue == Tag.Name.map.rawValue else {
            throw VaultHierarchyError.invalidField(context)
        }
        var fields: [String: Node] = [:]
        for (key, value) in mapping {
            guard case .scalar(let scalar) = key, key.tag.rawValue == Tag.Name.str.rawValue else {
                throw VaultHierarchyError.invalidField(context)
            }
            guard fields.updateValue(value, forKey: scalar.string) == nil else {
                throw VaultHierarchyError.duplicateField(scalar.string)
            }
        }
        return fields
    }

    private static func checkRecords(_ node: Node?, key: String, allowed: [String: Tag.Name]) throws {
        guard let node, case .sequence(let nodes) = node else {
            throw VaultHierarchyError.invalidField(key)
        }
        for record in nodes {
            try check(fields(in: record, context: key), allowed: allowed)
        }
    }

    private static func check(_ fields: [String: Node], allowed: [String: Tag.Name]) throws {
        for (key, value) in fields {
            guard let tag = allowed[key] else { throw VaultHierarchyError.unexpectedField(key) }
            guard value.tag.rawValue == tag.rawValue else { throw VaultHierarchyError.invalidField(key) }
        }
    }

    private static func validate(_ hierarchy: VaultHierarchy) throws {
        guard Set(hierarchy.rootOrder).count == hierarchy.rootOrder.count else {
            throw VaultHierarchyError.invalidField("rootOrder")
        }
        var ids: Set<UUID> = []
        for space in hierarchy.spaces {
            guard ids.insert(space.id).inserted else { throw VaultHierarchyError.duplicateID(space.id) }
        }
        let spaceIDs = ids
        var legacyNames: Set<String> = []
        for project in hierarchy.projects {
            guard ids.insert(project.id).inserted else { throw VaultHierarchyError.duplicateID(project.id) }
            if let spaceID = project.spaceID, !spaceIDs.contains(spaceID) {
                throw VaultHierarchyError.missingSpace(projectID: project.id, spaceID: spaceID)
            }
            if let legacyName = project.legacyProjectName, !legacyNames.insert(legacyName).inserted {
                throw VaultHierarchyError.duplicateLegacyProjectName(legacyName)
            }
        }
    }
}
