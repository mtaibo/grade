import Engine
import Foundation
import Testing
@testable import AppModel

struct RecordUndoTests {
    private func subject() -> SubjectRecord {
        let root = Node.group(Group(name: "Álgebra", combination: .weightedAverage, children: [
            WeightedChild(weight: 0.4, node: .grade(Grade(name: "Prácticas"))),
            WeightedChild(weight: 0.6, node: .grade(Grade(name: "Examen"))),
        ]))
        return SubjectRecord(subject: Subject(name: "Álgebra", ectsCredits: 6, root: root))
    }

    @Test func undoingRightAwayGivesBackWhatWasThere() {
        let before = subject()
        var after = before
        after.entries["Examen"] = GradeEntry(value: 7, outOf: 10)
        after.annotations = "de la IA"
        #expect(RecordUndo.undo(before: before, after: after, current: after) == before)
    }

    @Test func whatTheStudentDidAfterwardsStays() throws {
        let before = subject()
        var after = before
        after.entries["Examen"] = GradeEntry(value: 7, outOf: 10)
        var current = after
        current.entries["Prácticas"] = GradeEntry(value: 9, outOf: 10)
        current.annotations = "mías"
        let undone = try #require(RecordUndo.undo(before: before, after: after, current: current))
        #expect(undone.entries["Examen"] == nil)
        #expect(undone.entries["Prácticas"] == GradeEntry(value: 9, outOf: 10))
        #expect(undone.annotations == "mías")
    }

    @Test func theSameGradeChangedSinceIsAConflict() {
        let before = subject()
        var after = before
        after.entries["Examen"] = GradeEntry(value: 7, outOf: 10)
        var current = after
        current.entries["Examen"] = GradeEntry(value: 8, outOf: 10)
        #expect(RecordUndo.undo(before: before, after: after, current: current) == nil)
    }

    @Test func aGradeOnAPartThatWouldGoIsAConflict() {
        let before = subject()
        var after = before
        after.subject.root = .group(Group(name: "Álgebra", combination: .weightedAverage, children: [
            WeightedChild(weight: 1, node: .grade(Grade(name: "Proyecto"))),
        ]))
        #expect(RecordUndo.undo(before: before, after: after, current: after) == before)
        var current = after
        current.entries["Proyecto"] = GradeEntry(value: 5, outOf: 10)
        #expect(RecordUndo.undo(before: before, after: after, current: current) == nil)
    }

    @Test func aDateSetByTheAIGoesAndANewerOneStays() throws {
        let before = subject()
        var after = before
        after.ordinaryExamDate = Date(timeIntervalSinceReferenceDate: 1000)
        var current = after
        current.extraordinaryExamDate = Date(timeIntervalSinceReferenceDate: 2000)
        let undone = try #require(RecordUndo.undo(before: before, after: after, current: current))
        #expect(undone.ordinaryExamDate == nil)
        #expect(undone.extraordinaryExamDate == current.extraordinaryExamDate)
    }
}
