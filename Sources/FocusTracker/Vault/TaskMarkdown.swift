import Foundation

struct TaskMarkdownDraft: Sendable {
    let taskID: UUID
    let subtaskID: UUID?
    let fileName: String
    let revision: Data
    let markdown: String
}

enum TaskEditorMarkdown: Sendable {
    case create(String)
    case edit(String, replacing: TaskMarkdownDraft)
}

enum TaskMarkdownError: Error, Equatable, Sendable {
    case malformedSubtaskSections
    case reservedMarker
    case ambiguousSubtask(UUID)
    case unreadableBody
}

/// The plain parent body is followed by UUID-marked Markdown sections for
/// individual subtasks. The comments are hidden in rendered Markdown.
struct TaskMarkdown {
    private static let marker = "<!-- focus-tracker:subtask "
    private static let endMarker = "<!-- /focus-tracker:subtask -->"
    private static let sectionStart = "\n\n" + marker
    private static let headerEnd = " -->\n"
    private static let sectionEnd = "\n\n" + endMarker + "\n"

    private struct Section {
        let id: UUID
        let identifier: String
        var markdown: String
    }

    private var parent: String
    private var sections: [Section] = []

    init(body: String) throws {
        let parts = body.components(separatedBy: Self.sectionStart)
        parent = parts.first ?? ""
        guard !Self.containsMarker(parent) else { throw TaskMarkdownError.malformedSubtaskSections }
        var ids: Set<UUID> = []
        for part in parts.dropFirst() {
            guard let headerEnd = part.range(of: Self.headerEnd),
                  let footer = part.range(of: Self.sectionEnd, options: [.anchored, .backwards]),
                  headerEnd.upperBound <= footer.lowerBound else {
                throw TaskMarkdownError.malformedSubtaskSections
            }
            let identifier = String(part[..<headerEnd.lowerBound])
            let contents = String(part[headerEnd.upperBound..<footer.lowerBound])
            guard let id = UUID(uuidString: identifier), ids.insert(id).inserted,
                  !Self.containsMarker(contents) else {
                throw TaskMarkdownError.malformedSubtaskSections
            }
            sections.append(Section(id: id, identifier: identifier, markdown: contents))
        }
    }

    func description(for subtaskID: UUID?) -> String {
        guard let subtaskID else { return parent }
        return sections.first { $0.id == subtaskID }?.markdown ?? ""
    }

    mutating func setDescription(_ markdown: String, for subtaskID: UUID?) throws {
        guard !Self.containsMarker(markdown) else { throw TaskMarkdownError.reservedMarker }
        guard let subtaskID else {
            parent = markdown
            return
        }
        if let index = sections.firstIndex(where: { $0.id == subtaskID }) {
            if markdown.isEmpty { sections.remove(at: index) }
            else { sections[index].markdown = markdown }
        } else if !markdown.isEmpty {
            sections.append(Section(id: subtaskID, identifier: subtaskID.uuidString, markdown: markdown))
        }
    }

    var body: String {
        parent + sections.map {
            Self.sectionStart + $0.identifier + Self.headerEnd + $0.markdown + Self.sectionEnd
        }.joined()
    }

    private static func containsMarker(_ text: String) -> Bool {
        text.contains(marker) || text.contains(endMarker)
    }
}
