import Foundation

struct SpaceRecord: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    var name: String
    var icon: String?

    init(id: UUID = UUID(), name: String, icon: String? = nil) {
        self.id = id
        self.name = name
        self.icon = icon
    }
}

struct ProjectRecord: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    var name: String
    var spaceID: UUID?

    /// Original scalar from task frontmatter, independent of the current display name.
    let legacyProjectName: String?

    init(id: UUID = UUID(), name: String, spaceID: UUID? = nil, legacyProjectName: String? = nil) {
        self.id = id
        self.name = name
        self.spaceID = spaceID
        self.legacyProjectName = legacyProjectName
    }
}

/// Optional catalog placement for a task tree. An entry with no destination
/// explicitly unassigns a task that may still have a legacy project property.
struct TaskPlacementRecord: Equatable, Sendable, Codable {
    let taskID: UUID
    var projectID: UUID? = nil
    var spaceID: UUID? = nil
}

struct VaultHierarchy: Equatable, Sendable {
    var spaces: [SpaceRecord] = []
    var projects: [ProjectRecord] = []
    var placements: [TaskPlacementRecord] = []
    var rootOrder: [UUID] = []
}

/// IDs for new proposals are provisional until the reviewed catalog is saved.
struct LegacyProjectMigrationPreview: Sendable {
    let proposedProjects: [ProjectRecord]
    let projectIDByTaskID: [UUID: UUID]
    let hierarchySnapshot: VaultHierarchySnapshot
    let taskFiles: [String: Data]

    init(tasks: [TaskItem], taskFiles: [String: Data], hierarchySnapshot: VaultHierarchySnapshot) {
        var idsByLegacyName: [String: UUID] = [:]
        for project in hierarchySnapshot.hierarchy.projects {
            if let legacyName = project.legacyProjectName {
                idsByLegacyName[legacyName] = project.id
            }
        }

        var proposals: [ProjectRecord] = []
        var mapping: [UUID: UUID] = [:]
        for task in tasks {
            guard let name = task.project?.name else { continue }
            if let existingID = idsByLegacyName[name] {
                mapping[task.id] = existingID
            } else {
                let project = ProjectRecord(name: name, legacyProjectName: name)
                proposals.append(project)
                idsByLegacyName[name] = project.id
                mapping[task.id] = project.id
            }
        }

        proposedProjects = proposals
        projectIDByTaskID = mapping
        self.hierarchySnapshot = hierarchySnapshot
        self.taskFiles = taskFiles
    }
}

enum WorkspacePlacement: Hashable, Sendable {
    case unassigned
    case space(UUID)
    case project(UUID)
}

enum WorkspaceHierarchyEdit: Sendable {
    case createSpace(String, icon: String? = nil)
    case renameSpace(UUID, String)
    case editSpace(UUID, name: String, icon: String?)
    case deleteSpace(UUID)
    case createProject(String, spaceID: UUID)
    case editProject(UUID, name: String, spaceID: UUID?)
    case deleteProject(UUID)
    case placeTask(UUID, WorkspacePlacement)
}

enum WorkspaceHierarchyEditError: Error, Equatable, Sendable, LocalizedError {
    case emptyName
    case missingSpace(UUID)
    case missingProject(UUID)
    case placementAlreadyExists(UUID)
    case createRollbackFailed(failure: String)

    var errorDescription: String? {
        switch self {
        case .emptyName: "Enter a name."
        case .missingSpace: "This Space is no longer available."
        case .missingProject: "This Project is no longer available."
        case .placementAlreadyExists: "There is already a placement for this task ID."
        case .createRollbackFailed(let failure): "Task creation failed: \(failure). The unused placement needs review."
        }
    }
}
