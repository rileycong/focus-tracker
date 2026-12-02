import Foundation
import Yams

struct WorkspaceScopePageDraft: Sendable {
    let scopeID: UUID
    let path: String
    let revision: Data?
    let markdown: String
}

struct WorkspaceScopePage {
    static let idKey = "focus_tracker_scope_id"
    let id: UUID?
    let body: String
    private let header: Data?

    init(bytes: Data) throws {
        guard let text = String(data: bytes, encoding: .utf8) else {
            throw WorkspaceScopePageError.invalidMarkdown
        }
        let withoutBOM = text.hasPrefix("\u{FEFF}") ? text.dropFirst() : text[...]
        let firstLine = withoutBOM.prefix(while: { !$0.isNewline })
        guard firstLine == "---" else {
            id = nil
            body = text
            header = nil
            return
        }
        let split = try FrontmatterCodec.split(text)
        if let yaml = try Yams.compose(yaml: split.frontmatter) {
            guard case .mapping(let fields) = yaml else { throw WorkspaceScopePageError.invalidMarkdown }
            let ids = fields.filter { $0.key.string == Self.idKey }
            if ids.isEmpty {
                id = nil
            } else {
                guard ids.count == 1, let rawID = ids.first?.value.string, let uuid = UUID(uuidString: rawID) else {
                    throw WorkspaceScopePageError.invalidMarkdown
                }
                id = uuid
            }
        } else {
            id = nil
        }
        let bodyBytes = Data(split.body.utf8)
        guard bytes.suffix(bodyBytes.count).elementsEqual(bodyBytes) else {
            throw WorkspaceScopePageError.invalidMarkdown
        }
        body = split.body
        header = Data(bytes.dropLast(bodyBytes.count))
    }

    static func newPage(id: UUID, markdown: String) -> Data {
        Data("---\n\(Self.idKey): \(id.uuidString)\n---\n\(markdown)".utf8)
    }

    func replacingBody(_ markdown: String, scopeID: UUID) throws -> Data {
        guard var header else { return Self.newPage(id: scopeID, markdown: markdown) }
        if id == nil {
            guard let newline = header.firstIndex(of: 10) else { throw WorkspaceScopePageError.invalidMarkdown }
            let lineEnd = newline > 0 && header[newline - 1] == 13 ? "\r\n" : "\n"
            header.insert(contentsOf: "\(Self.idKey): \(scopeID.uuidString)\(lineEnd)".utf8, at: newline + 1)
        }
        if header.last != 10 { header.append(10) }
        header.append(contentsOf: markdown.utf8)
        return header
    }
}

enum WorkspaceScopePageError: Error, LocalizedError {
    case invalidMarkdown

    var errorDescription: String? { "The page contains invalid Markdown frontmatter or scope metadata." }
}

extension VaultFolderLayout {
    func pagesByScope(in candidates: [String]) throws -> [UUID: [String]] {
        var paths: [UUID: [String]] = [:]
        for path in candidates {
            guard try entry(path) == .file else { continue }
            let bytes = try Data(contentsOf: url(for: path))
            guard bytes.range(of: Data(WorkspaceScopePage.idKey.utf8)) != nil,
                  let document = try? WorkspaceScopePage(bytes: bytes), let id = document.id else { continue }
            paths[id, default: []].append(path)
        }
        return paths
    }

    func scopePage(_ id: UUID, hierarchy: VaultHierarchy) throws -> WorkspaceScopePageDraft {
        guard hierarchy.spaces.contains(where: { $0.id == id }) || hierarchy.projects.contains(where: { $0.id == id })
        else { throw VaultFolderError.missingScope(id) }
        let paths = try pagesByScope(in: inventory().pageCandidates)[id, default: []]
        guard paths.count <= 1 else { throw VaultFolderError.duplicatePage(id) }
        guard let path = paths.first ?? Self.scopePaths(hierarchy).paths[id]?.page
        else { throw VaultFolderError.missingScope(id) }
        switch try entry(path) {
        case .absent:
            return WorkspaceScopePageDraft(scopeID: id, path: path, revision: nil, markdown: "")
        case .file:
            let bytes = try Data(contentsOf: url(for: path))
            let page = try WorkspaceScopePage(bytes: bytes)
            guard page.id == nil || page.id == id else { throw VaultFolderError.conflictingPage(path) }
            return WorkspaceScopePageDraft(scopeID: id, path: path, revision: bytes, markdown: page.body)
        case .directory, .unsafe:
            throw VaultFolderError.unsafePath(path)
        }
    }
}
