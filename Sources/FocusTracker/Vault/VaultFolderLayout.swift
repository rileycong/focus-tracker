import Foundation

/// Paths in this type are relative to the vault's Tasks directory.
struct VaultFolderLayout {
    let root: URL

    struct Inventory {
        var tasks: [String] = []
        var pageCandidates: [String] = []
        var ignoredDirectories: [String] = []
        var warnings: [VaultStore.LoadWarning] = []
    }

    enum EntryKind: Equatable {
        case absent, directory, file, unsafe
    }

    struct ScopePath {
        let id: UUID
        let name: String
        let folder: String

        var page: String { "\(folder)/\(folder.split(separator: "/").last.map(String.init) ?? name).md" }
        var taskFolder: String { folder + "/Tasks" }
        var wikiLink: String { "[[Tasks/\(page.dropLast(3))]]" }
    }

    func inventory() throws -> Inventory {
        var inventory = Inventory()
        for path in try children(of: "") {
            switch try entry(path) {
            case .file:
                if Self.isMarkdown(path) { inventory.tasks.append(path) }
            case .directory:
                do {
                    let recognized = try scanSpace(path, into: &inventory)
                    if !recognized { inventory.ignoredDirectories.append(path) }
                } catch {
                    inventory.warnings.append(.init(fileName: path, underlyingError: error))
                }
            case .unsafe:
                if Self.isMarkdown(path) || !path.hasPrefix(".") {
                    inventory.warnings.append(.init(fileName: path, underlyingError: VaultFolderError.unsafePath(path)))
                }
            case .absent: break
            }
        }
        inventory.tasks.sort()
        return inventory
    }

    private func scanSpace(_ path: String, into inventory: inout Inventory) throws -> Bool {
        let children = try children(of: path)
        var recognized = try collectPages(children, into: &inventory)
        let directTasks = path + "/Tasks"
        recognized = try collectTasks(in: directTasks, into: &inventory) || recognized
        for project in children where project != directTasks && !Self.isHidden(project) {
            guard try entry(project) == .directory else { continue }
            do {
                let hasTasks = try collectTasks(in: project + "/Tasks", into: &inventory)
                let hasPages = try collectPages(self.children(of: project), into: &inventory)
                recognized = recognized || hasTasks || hasPages
            } catch {
                inventory.warnings.append(.init(fileName: project, underlyingError: error))
            }
        }
        return recognized
    }

    private func collectPages(_ paths: [String], into inventory: inout Inventory) throws -> Bool {
        var hasIndex = false
        for path in paths where Self.isMarkdown(path) {
            guard try entry(path) == .file else { continue }
            inventory.pageCandidates.append(path)
            let parent = path.split(separator: "/").dropLast().last
            if let parent, path.hasSuffix("/\(parent).md") { hasIndex = true }
        }
        return hasIndex
    }

    private func collectTasks(in bucket: String, into inventory: inout Inventory) throws -> Bool {
        switch try entry(bucket) {
        case .absent: return false
        case .directory:
            for path in try children(of: bucket) where Self.isMarkdown(path) {
                switch try entry(path) {
                case .file: inventory.tasks.append(path)
                case .unsafe:
                    inventory.warnings.append(.init(fileName: path, underlyingError: VaultFolderError.unsafePath(path)))
                case .directory, .absent: break
                }
            }
            return true
        case .file, .unsafe:
            throw VaultFolderError.unsafePath(bucket)
        }
    }

    private func children(of path: String) throws -> [String] {
        let url = path.isEmpty ? root : url(for: path)
        return try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            .map { path.isEmpty ? $0.lastPathComponent : path + "/" + $0.lastPathComponent }
            .filter { !Self.isHidden($0) }
            .sorted()
    }

    func url(for path: String) -> URL { root.appendingPathComponent(path, isDirectory: false) }

    /// Check every component with lstat so a symlink never redirects a
    /// managed task or page into an unrelated part of the vault.
    func entry(_ path: String) throws -> EntryKind {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw VaultFolderError.unsafePath(path)
        }
        guard try Self.kind(at: root) == .directory else { throw VaultFolderError.unsafePath("Tasks") }
        var current = root
        for (index, component) in components.enumerated() {
            current.appendPathComponent(String(component))
            let kind = try Self.kind(at: current)
            if index == components.count - 1 || kind == .absent { return kind }
            guard kind == .directory else { throw VaultFolderError.unsafePath(path) }
        }
        return .absent
    }

    func createParent(of path: String) throws {
        var current: [Substring] = []
        for component in path.split(separator: "/").dropLast() {
            current.append(component)
            let folder = current.joined(separator: "/")
            if try entry(folder) == .absent {
                do {
                    try FileManager.default.createDirectory(at: url(for: folder), withIntermediateDirectories: false)
                } catch {
                    guard try entry(folder) == .directory else { throw error }
                }
            }
            guard try entry(folder) == .directory else { throw VaultFolderError.unsafePath(folder) }
        }
    }

    private static func kind(at url: URL) throws -> EntryKind {
        var status = stat()
        guard Darwin.lstat(url.path, &status) == 0 else {
            if errno == ENOENT { return .absent }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        switch status.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: return .file
        default: return .unsafe
        }
    }

    private static func isMarkdown(_ path: String) -> Bool { path.lowercased().hasSuffix(".md") }

    private static func isHidden(_ path: String) -> Bool {
        path.split(separator: "/").last?.hasPrefix(".") == true
    }

    static func component(for name: String) throws -> String {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/\\:#|^[]%").union(.controlCharacters)
        guard !text.isEmpty, !text.hasPrefix("."), !text.hasSuffix("."),
              text.utf8.count < 250, !text.unicodeScalars.contains(where: forbidden.contains),
              key(text) != "tasks" else { throw VaultFolderError.invalidName(name) }
        return text
    }

    static func key(_ path: String) -> String {
        path.precomposedStringWithCanonicalMapping.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    static func scopePaths(_ hierarchy: VaultHierarchy) -> (paths: [UUID: ScopePath], issues: [String]) {
        var paths: [UUID: ScopePath] = [:]
        var issues: [String] = []
        for space in hierarchy.spaces {
            do {
                paths[space.id] = ScopePath(id: space.id, name: space.name, folder: try component(for: space.name))
            } catch { issues.append(error.localizedDescription) }
        }
        for group in Dictionary(grouping: paths.values, by: { key($0.folder) }).values where group.count > 1 {
            issues.append(VaultFolderError.conflictingFolder(group.map(\.folder).sorted().joined(separator: ", ")).localizedDescription)
            for path in group { paths.removeValue(forKey: path.id) }
        }
        for project in hierarchy.projects {
            if let spaceID = project.spaceID, paths[spaceID] == nil { continue }
            do {
                let name = try component(for: project.name)
                let folder = project.spaceID.flatMap { paths[$0]?.folder }.map { $0 + "/" + name } ?? name
                paths[project.id] = ScopePath(id: project.id, name: project.name, folder: folder)
            } catch { issues.append(error.localizedDescription) }
        }
        for group in Dictionary(grouping: paths.values, by: { key($0.folder) }).values where group.count > 1 {
            issues.append(VaultFolderError.conflictingFolder(group.map(\.folder).sorted().joined(separator: ", ")).localizedDescription)
            for path in group { paths.removeValue(forKey: path.id) }
        }
        return (paths, issues.sorted())
    }
}

enum VaultFolderError: Error, Equatable, LocalizedError {
    case invalidName(String)
    case conflictingFolder(String)
    case unsafePath(String)
    case missingScope(UUID)
    case conflictingPage(String)
    case duplicatePage(UUID)
    case stalePage(String)

    var errorDescription: String? {
        switch self {
        case .invalidName(let name): "“\(name)” cannot be used as an Obsidian folder name."
        case .conflictingFolder(let path): "These Spaces or Projects would share a folder: \(path)."
        case .unsafePath(let path): "Tasks/\(path) has an incompatible file or folder."
        case .missingScope: "Choose a Space and a unique folder name for this page."
        case .conflictingPage(let path): "Tasks/\(path) is already linked to a different Space or Project."
        case .duplicatePage: "Several pages have this Space or Project ID."
        case .stalePage(let path): "Tasks/\(path) changed since the editor opened. Reopen it to get the current version."
        }
    }
}
