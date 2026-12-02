import CryptoKit
import Foundation

/// Resolves one placement for each tree while continuing to read legacy
/// project names. An explicit invalid placement stays visible in All Tasks.
struct TaskWorkspaceCatalog {
    let spaces: [SpaceRecord]
    let projects: [ProjectRecord]
    let membershipByTaskID: [UUID: TaskPresentationMembership]
    let projectNames: [UUID: String]
    private let spaceNames: [UUID: String]

    init(tasks: [TaskItem], hierarchy: VaultHierarchy) {
        let spaceIDs = Set(hierarchy.spaces.map(\.id))
        let projectsByID = Dictionary(uniqueKeysWithValues: hierarchy.projects.map { ($0.id, $0) })
        let placements = Dictionary(grouping: hierarchy.placements, by: \.taskID)
        var projects = hierarchy.projects
        var legacy = Dictionary(uniqueKeysWithValues: projects.compactMap { project in
            project.legacyProjectName.map { ($0, project) }
        })
        var occupiedIDs = spaceIDs.union(projectsByID.keys)
        var memberships: [UUID: TaskPresentationMembership] = [:]
        for task in tasks {
            if let records = placements[task.id] {
                memberships[task.id] = Self.resolve(records, spaces: spaceIDs, projects: projectsByID)
            } else if let name = task.project?.name {
                if let project = legacy[name] {
                    memberships[task.id] = .project(id: project.id, spaceID: project.spaceID)
                } else {
                    let id = Self.legacyID(name, avoiding: &occupiedIDs)
                    let project = ProjectRecord(id: id, name: name, legacyProjectName: name)
                    legacy[name] = project
                    projects.append(project)
                    memberships[task.id] = .project(id: id, spaceID: nil)
                }
            } else {
                memberships[task.id] = .unassigned
            }
        }
        spaces = hierarchy.spaces
        self.projects = projects
        membershipByTaskID = memberships
        projectNames = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0.name) })
        spaceNames = Dictionary(uniqueKeysWithValues: spaces.map { ($0.id, $0.name) })
    }

    func placementLabel(for rootTaskID: UUID, includeParentSpace: Bool = true) -> String? {
        switch membershipByTaskID[rootTaskID] {
        case .space(let id):
            return spaceNames[id]
        case .project(let id, let spaceID):
            guard let project = projectNames[id] else { return nil }
            guard includeParentSpace, let space = spaceID.flatMap({ spaceNames[$0] }) else { return project }
            return "\(space) / \(project)"
        case .unassigned, .unresolved, nil:
            return nil
        }
    }

    private static func resolve(
        _ records: [TaskPlacementRecord], spaces: Set<UUID>, projects: [UUID: ProjectRecord]
    ) -> TaskPresentationMembership {
        guard records.count == 1, let placement = records.first else { return .unresolved }
        switch (placement.projectID, placement.spaceID) {
        case (let id?, nil):
            guard let project = projects[id] else { return .unresolved }
            return .project(id: id, spaceID: project.spaceID)
        case (nil, let id?): return spaces.contains(id) ? .space(id) : .unresolved
        case (nil, nil): return .unassigned
        case (_?, _?): return .unresolved
        }
    }

    /// The UUID identifies an unmaterialized project within this workspace.
    /// It never replaces a task UUID or a persisted catalog reference.
    private static func legacyID(_ name: String, avoiding occupied: inout Set<UUID>) -> UUID {
        var salt = 0
        while true {
            let input = "FocusTracker/legacy-project/\(salt)/\(name.precomposedStringWithCanonicalMapping)"
            let bytes = Array(SHA256.hash(data: Data(input.utf8)))
            let id = UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5],
                                 (bytes[6] & 0x0F) | 0x80, bytes[7], (bytes[8] & 0x3F) | 0x80,
                                 bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
            if occupied.insert(id).inserted { return id }
            salt += 1
        }
    }
}
