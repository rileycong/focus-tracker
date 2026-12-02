import Foundation

struct VaultFolderPreview: Sendable {
    struct Page: Identifiable, Sendable {
        let id: UUID
        let source: String?
        let destination: String
        let wikiLink: String
    }

    struct Task: Identifiable, Sendable {
        let id: UUID
        let source: String
        let destination: String
        let wikiLink: String?
    }

    struct File: Equatable, Sendable {
        let source: String?
        let destination: String
        let revision: Data?
        let replacement: Data?
    }

    let snapshot: VaultHierarchySnapshot
    let hierarchy: VaultHierarchy
    let taskPaths: [UUID: String]
    let taskBytes: [UUID: Data]
    var pageBytes: [String: Data] = [:]
    var files: [File] = []
    var pages: [Page] = []
    var tasks: [Task] = []
    var issues: [String] = []
    var linkUpdates: [String] = []

    var hasChanges: Bool { !files.isEmpty || hierarchy != snapshot.hierarchy }
}

enum VaultFolderUpgradeError: Error, Equatable, LocalizedError {
    case stalePreview
    case busy
    case needsReview
    case interrupted(String)

    var errorDescription: String? {
        switch self {
        case .stalePreview: "The vault changed since this preview. Review the folder changes again."
        case .busy: "Finish the current vault or session operation before organizing the vault."
        case .needsReview: "Resolve the listed issues before organizing the vault."
        case .interrupted(let reason): "The upgrade stopped after writing some changes. Review a fresh preview to continue. \(reason)"
        }
    }
}

extension VaultFolderLayout {
    private struct ScopeNote {
        let scope: ScopePath
        let source: String?
        let bytes: Data?
        let page: WorkspaceScopePage?
    }

    func preview(
        snapshot: VaultHierarchySnapshot, tasks: [TaskItem], paths: [UUID: String], bytes: [UUID: Data],
        bodies: [UUID: String], warnings: [VaultStore.LoadWarning]
    ) throws -> VaultFolderPreview {
        let catalog = TaskWorkspaceCatalog(tasks: tasks, hierarchy: snapshot.hierarchy)
        var hierarchy = snapshot.hierarchy
        let storedProjectIDs = Set(hierarchy.projects.map(\.id))
        hierarchy.projects.append(contentsOf: catalog.projects.filter { !storedProjectIDs.contains($0.id) })
        let scopes = Self.scopePaths(hierarchy)
        var plan = VaultFolderPreview(snapshot: snapshot, hierarchy: hierarchy, taskPaths: paths, taskBytes: bytes)
        plan.issues = scopes.issues + warnings.compactMap { warning in
            if let error = warning.underlyingError as? VaultStoreError, case .subdirectoryIgnored = error {
                return nil
            }
            return warning.description
        }

        let notes = try scopeNotes(scopes.paths.values.sorted { $0.page < $1.page }, issues: &plan.issues)
        let destinations = taskDestinations(
            tasks: tasks, paths: paths, catalog: catalog, hierarchy: hierarchy,
            scopes: Dictionary(uniqueKeysWithValues: notes.map { ($0.scope.id, $0.scope) }),
            issues: &plan.issues)
        let moves = notes.compactMap { note in
            note.source.flatMap { $0 == note.scope.page ? nil : ($0, note.scope.page) }
        } + destinations.compactMap { task in
            task.source == task.destination ? nil : (task.source, task.destination)
        }
        let rewrite = try ManagedWikiLinks(moves: moves)

        for note in notes {
            let scope = note.scope
            let originalBody = note.page?.body ?? ""
            let body = rewrite.replacingLinks(in: originalBody)
            if let bytes = note.bytes, let source = note.source { plan.pageBytes[source] = bytes }
            let needsContent = note.page?.id == nil || body != originalBody
            if needsContent || note.source != scope.page {
                let replacement = try needsContent
                    ? note.page?.replacingBody(body, scopeID: scope.id)
                        ?? WorkspaceScopePage.newPage(id: scope.id, markdown: body)
                    : nil
                plan.pages.append(.init(id: scope.id, source: note.source, destination: scope.page,
                                        wikiLink: scope.wikiLink))
                plan.files.append(.init(source: note.source, destination: scope.page,
                                        revision: note.bytes, replacement: replacement))
                if body != originalBody { plan.linkUpdates.append(scope.page) }
            }
        }
        for task in destinations {
            guard let revision = bytes[task.id], let originalBody = bodies[task.id] else { continue }
            do {
                var body = rewrite.replacingLinks(in: originalBody)
                if body != originalBody { plan.linkUpdates.append(task.destination) }
                var addedLink: String?
                if let wikiLink = task.wikiLink, !body.contains(wikiLink) {
                    var markdown = try TaskMarkdown(body: body)
                    let parent = markdown.description(for: nil)
                    try markdown.setDescription(Self.appendingScopeLink(wikiLink, to: parent), for: nil)
                    body = markdown.body
                    addedLink = wikiLink
                }
                guard body != originalBody || task.source != task.destination else { continue }
                var replacement: Data?
                if body != originalBody {
                    let previous = Data(originalBody.utf8)
                    guard revision.suffix(previous.count).elementsEqual(previous) else {
                        throw TaskMarkdownError.unreadableBody
                    }
                    var contents = Data(revision.dropLast(previous.count))
                    if contents.last != 10 { contents.append(10) }
                    contents.append(contentsOf: body.utf8)
                    replacement = contents
                }
                plan.tasks.append(.init(id: task.id, source: task.source, destination: task.destination,
                                        wikiLink: addedLink))
                plan.files.append(.init(source: task.source, destination: task.destination,
                                        revision: revision, replacement: replacement))
            } catch {
                plan.issues.append("Tasks/\(task.source): The task's Markdown could not be prepared safely.")
            }
        }
        plan.issues.sort()
        plan.linkUpdates.sort()
        return plan
    }

    private func scopeNotes(_ scopes: [ScopePath], issues: inout [String]) throws -> [ScopeNote] {
        let existingPages = try pagesByScope(in: inventory().pageCandidates)
        return scopes.compactMap { scope in
            do {
                let paths = existingPages[scope.id, default: []]
                guard paths.count <= 1 else { throw VaultFolderError.duplicatePage(scope.id) }
                let source: String?
                switch try entry(scope.page) {
                case .file:
                    guard paths.isEmpty || paths == [scope.page] else { throw VaultFolderError.conflictingPage(scope.page) }
                    source = scope.page
                case .absent: source = paths.first
                case .directory, .unsafe: throw VaultFolderError.unsafePath(scope.page)
                }
                let bytes = try source.map { try Data(contentsOf: url(for: $0)) }
                let page = try bytes.map(WorkspaceScopePage.init(bytes:))
                if let id = page?.id, id != scope.id { throw VaultFolderError.conflictingPage(scope.page) }
                return ScopeNote(scope: scope, source: source, bytes: bytes, page: page)
            } catch {
                issues.append("Tasks/\(scope.page): \(error.localizedDescription)")
                return nil
            }
        }
    }

    private func taskDestinations(
        tasks: [TaskItem], paths: [UUID: String], catalog: TaskWorkspaceCatalog, hierarchy: VaultHierarchy,
        scopes: [UUID: ScopePath], issues: inout [String]
    ) -> [VaultFolderPreview.Task] {
        let explicitlyPlaced = Set(hierarchy.placements.map(\.taskID))
        var reserved: Set<String> = []
        return tasks.compactMap { task in
            guard let source = paths[task.id], let filename = source.split(separator: "/").last else { return nil }
            let scopeID: UUID?
            switch catalog.membershipByTaskID[task.id] {
            case .project(let id, _), .space(let id): scopeID = id
            case .unassigned:
                if source.contains("/"), !explicitlyPlaced.contains(task.id) {
                    issues.append("Tasks/\(source) is already in a folder. Set its placement to include it in the preview.")
                    return nil
                }
                scopeID = nil
            case .unresolved, nil:
                issues.append("Tasks/\(source) has an unresolved placement.")
                return nil
            }
            let scope = scopeID.flatMap { scopes[$0] }
            if scopeID != nil && scope == nil {
                issues.append("Tasks/\(source) needs a valid destination Space or Project.")
                return nil
            }
            let destination = scope.map { "\($0.taskFolder)/\(filename)" } ?? String(filename)
            do {
                if source != destination {
                    guard try entry(destination) == .absent else { throw VaultFolderError.unsafePath(destination) }
                }
                guard reserved.insert(Self.key(destination)).inserted else {
                    throw VaultFolderError.conflictingFolder(destination)
                }
                return .init(id: task.id, source: source, destination: destination, wikiLink: scope?.wikiLink)
            } catch {
                issues.append("Tasks/\(source): \(error.localizedDescription)")
                return nil
            }
        }
    }

    private static func appendingScopeLink(_ link: String, to parent: String) -> String {
        let newline = parent.contains("\r\n") ? "\r\n" : "\n"
        let separation = parent.hasSuffix(newline + newline) ? ""
            : parent.hasSuffix(newline) ? newline : newline + newline
        return parent + separation + link + newline
    }
}

/// Rewrites vault-qualified wiki targets in managed Markdown bodies. Fenced
/// code, lines containing inline code, and escaped links stay literal.
private struct ManagedWikiLinks {
    let replacements: [String: String]
    let pattern: NSRegularExpression

    init(moves: [(String, String)]) throws {
        var replacements: [String: String] = [:]
        for (source, destination) in moves {
            replacements["Tasks/\(source)"] = "Tasks/\(destination)"
            replacements["Tasks/\(source.dropLast(3))"] = "Tasks/\(destination.dropLast(3))"
        }
        self.replacements = replacements
        pattern = try NSRegularExpression(pattern: #"(?<!\\)\[\[(Tasks/[^#|\]\r\n]+)(?:[#|][^\]\r\n]*)?\]\]"#)
    }

    func replacingLinks(in markdown: String) -> String {
        guard !replacements.isEmpty, markdown.contains("[[Tasks/") else { return markdown }
        var result = ""
        var cursor = markdown.startIndex
        var fence: (marker: Character, count: Int)?
        for line in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let trimmed = line.drop(while: \.isWhitespace)
            if let marker = trimmed.first, marker == "`" || marker == "~" {
                let run = trimmed.prefix { $0 == marker }
                if let open = fence {
                    if marker == open.marker, run.count >= open.count,
                       trimmed.dropFirst(run.count).allSatisfy(\.isWhitespace) { fence = nil }
                    continue
                } else if run.count >= 3 {
                    fence = (marker, run.count)
                    continue
                }
            }
            guard fence == nil, !line.contains("`"), !line.hasPrefix("    "), !line.hasPrefix("\t") else { continue }
            let original = String(line)
            var updated = original
            for match in pattern.matches(in: original, range: NSRange(original.startIndex..., in: original)).reversed() {
                guard let range = Range(match.range(at: 1), in: original),
                      let destination = replacements[String(original[range])] else { continue }
                updated.replaceSubrange(range, with: destination)
            }
            if updated != original {
                result += markdown[cursor..<line.startIndex]
                result += updated
                cursor = line.endIndex
            }
        }
        return result + markdown[cursor...]
    }
}
