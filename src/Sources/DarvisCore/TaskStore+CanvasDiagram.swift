import Foundation

extension TaskStore {
    public func conversationRoot(of turn: UUID) -> UUID? { lineTarget(turn: turn)?.chain }

    @discardableResult
    public func changeCanvasDiagram(root: UUID, _ change: @Sendable (CanvasDiagram?) throws -> CanvasDiagram) throws -> CanvasDiagram {
        guard !migrationFrozen else { throw MigrationPreparationFailure.frozen }
        guard let index = records.firstIndex(where: { $0.id == root }), records[index].kind == .conversation,
              records[index].parentTaskID == nil else { throw DarvisError.missingTask }
        let diagram = try change(records[index].canvasDiagram)
        var next = records
        next[index].canvasDiagram = diagram
        try persist(next)
        records = next
        return diagram
    }
}
