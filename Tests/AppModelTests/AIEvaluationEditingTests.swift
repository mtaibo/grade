import Engine
import Foundation
import Testing
@testable import AppModel

struct AIEvaluationEditingTests {
    @MainActor private static func makeLibrary() -> Library {
        let dir = URL.temporaryDirectory.appending(path: "grade-ai-eval-edit-\(UUID().uuidString)")
        return Library(fileURL: dir.appending(path: "library.json"))
    }

    @MainActor @Test func snapshotEmitsStableIDsForItemsAndGroups() throws {
        let library = Self.makeLibrary()
        let subjectID = library.addSubject(.algoritmos, year: 2, term: 3)
        let snapshot = library.aiSnapshot(now: ScheduleTests.day(11, 1))
        let subject = try #require(snapshot.courses.flatMap(\.subjects).first { $0.id == subjectID })

        #expect(subject.ordinary.evaluation.id == "root")
        let children = try #require(subject.ordinary.evaluation.children)
        #expect(!children.isEmpty)
        for child in children {
            #expect(child.id != nil && !child.id!.isEmpty)
            for grand in child.children ?? [] {
                #expect(grand.id != nil && !grand.id!.isEmpty)
            }
        }
    }

    @MainActor @Test func updateItemRenamesAndUpdatesWeightsWithRoundingTolerance() throws {
        let library = Self.makeLibrary()
        let root = Node.group(Group(
            name: "Algoritmos",
            combination: .weightedAverage,
            children: [
                WeightedChild(
                    weight: 0.4,
                    node: .group(Group(
                        name: "Prácticas",
                        combination: .weightedAverage,
                        children: [
                            WeightedChild(weight: 0.34, node: .grade(Grade(name: "TGR 1"))),
                            WeightedChild(weight: 0.33, node: .grade(Grade(name: "TGR 2"))),
                            WeightedChild(weight: 0.33, node: .grade(Grade(name: "TGR 3"))),
                        ]
                    ))
                ),
                WeightedChild(weight: 0.6, node: .grade(Grade(name: "Examen final", isFinalExam: true))),
            ]
        ))
        let subjectID = library.addSubject(Subject(name: "Algoritmos", ectsCredits: 6, root: root), year: 2, term: 3)
        let initial = library.aiSnapshot(now: ScheduleTests.day(11, 1))
        let alg = try #require(initial.courses.flatMap(\.subjects).first { $0.id == subjectID })
        let practicas = try #require(alg.ordinary.evaluation.children?.first { $0.name == "Prácticas" })
        let children = try #require(practicas.children)
        let first = children[0]
        let second = children[1]
        let third = children[2]

        library.setEntry(GradeEntry(value: 7.5, outOf: 10), forLeaf: first.name, in: subjectID, session: .ordinary)
        var record = try #require(library.record(id: subjectID))

        // Rename first item and set three TGR weights to 0.3333 each (sum = 0.9999, within tolerance).
        try AIEvaluationEditing.updateItem(
            AIUpdateItemSpec(
                itemID: first.id,
                name: "Práctica 1 (renombrada)",
                weight: 0.3333,
                siblingWeights: [
                    try #require(second.id): 0.3333,
                    try #require(third.id): 0.3333,
                ],
                minimum: AIMinimumSpec(threshold: 4, consequence: "cap_at", cap: 4.5),
                recovery: AIRecoverySpec(rule: "saved_if_at_least", threshold: 5)
            ),
            on: &record,
            session: .ordinary
        )
        library.update(record)

        let updated = try #require(library.record(id: subjectID))
        // Entered grade moved seamlessly to the new name!
        #expect(updated.entries["Práctica 1 (renombrada)"]?.value == 7.5)
        #expect(updated.entries[first.name] == nil)

        // Weights that don't add up to 100% are rejected.
        var badRecord = updated
        #expect(throws: AIEvaluationError.self) {
            try AIEvaluationEditing.updateItem(
                AIUpdateItemSpec(itemID: first.id, weight: 0.8),
                on: &badRecord,
                session: .ordinary
            )
        }
    }

    @MainActor @Test func addAndRemoveItemInNestedGroupPreservesRemainingGrades() throws {
        let library = Self.makeLibrary()
        let root = Node.group(Group(
            name: "Algoritmos",
            combination: .weightedAverage,
            children: [
                WeightedChild(
                    weight: 0.4,
                    node: .group(Group(
                        name: "Prácticas",
                        combination: .weightedAverage,
                        children: [
                            WeightedChild(weight: 0.5, node: .grade(Grade(name: "TGR 1"))),
                            WeightedChild(weight: 0.5, node: .grade(Grade(name: "TGR 2"))),
                        ]
                    ))
                ),
                WeightedChild(weight: 0.6, node: .grade(Grade(name: "Examen final", isFinalExam: true))),
            ]
        ))
        let subjectID = library.addSubject(Subject(name: "Algoritmos", ectsCredits: 6, root: root), year: 2, term: 3)
        library.setEntry(GradeEntry(value: 8, outOf: 10), forLeaf: "TGR 1", in: subjectID, session: .ordinary)
        library.setEntry(GradeEntry(value: 6, outOf: 10), forLeaf: "TGR 2", in: subjectID, session: .ordinary)

        let snap = library.aiSnapshot(now: ScheduleTests.day(11, 1))
        let subj = try #require(snap.courses.flatMap(\.subjects).first { $0.id == subjectID })
        let practicas = try #require(subj.ordinary.evaluation.children?.first { $0.name == "Prácticas" })
        let tgr1 = try #require(practicas.children?.first { $0.name == "TGR 1" })
        let tgr2 = try #require(practicas.children?.first { $0.name == "TGR 2" })

        var record = try #require(library.record(id: subjectID))

        // Add TGR 3 with 1/3 each (0.3333 * 3 = 0.9999).
        try AIEvaluationEditing.addItem(
            AIAddItemSpec(
                parentID: practicas.id,
                item: AIEvaluationNodeSpec(kind: "grade", name: "TGR 3", weight: 0.3333),
                siblingWeights: [
                    try #require(tgr1.id): 0.3333,
                    try #require(tgr2.id): 0.3333,
                ]
            ),
            on: &record,
            session: .ordinary
        )
        #expect(record.entries["TGR 1"]?.value == 8)
        #expect(record.entries["TGR 2"]?.value == 6)

        // Remove TGR 2 and give 0.5 / 0.5 to TGR 1 and TGR 3.
        try AIEvaluationEditing.removeItem(
            AIRemoveItemSpec(
                itemID: tgr2.id,
                siblingWeights: [
                    try #require(tgr1.id): 0.5,
                    "TGR 3": 0.5,
                ]
            ),
            on: &record,
            session: .ordinary
        )
        #expect(record.entries["TGR 1"]?.value == 8)
        #expect(record.entries["TGR 2"] == nil)
    }

    @MainActor @Test func setEvaluationReplacesTreePreservingGradesByStableIDAndSupportsFormulas() throws {
        let library = Self.makeLibrary()
        let root = Node.group(Group(
            name: "Física",
            combination: .weightedAverage,
            children: [
                WeightedChild(weight: 0.4, node: .grade(Grade(name: "Prácticas"))),
                WeightedChild(weight: 0.6, node: .grade(Grade(name: "Examen", isFinalExam: true))),
            ]
        ))
        let subjectID = library.addSubject(Subject(name: "Física", ectsCredits: 6, root: root), year: 1, term: 1)
        library.setEntry(GradeEntry(value: 9, outOf: 10), forLeaf: "Prácticas", in: subjectID, session: .ordinary)
        library.setEntry(GradeEntry(value: 7, outOf: 10), forLeaf: "Examen", in: subjectID, session: .ordinary)

        let snap = library.aiSnapshot(now: ScheduleTests.day(11, 1))
        let subj = try #require(snap.courses.flatMap(\.subjects).first { $0.id == subjectID })
        let practicasID = try #require(subj.ordinary.evaluation.children?.first { $0.name == "Prácticas" }?.id)

        var record = try #require(library.record(id: subjectID))
        let before = record

        // Replace tree with a formula keeping Prácticas's stable id (renamed to "Laboratorio"),
        // dropping Examen's id (so Examen's grade is dropped).
        try AIEvaluationEditing.setEvaluation(
            AIEvaluationNodeSpec(
                kind: "formula",
                name: "Nota final",
                expression: "0,3 * L + 0,7 * E",
                children: [
                    AIEvaluationNodeSpec(id: practicasID, kind: "grade", name: "Laboratorio", variable: "L", scaleMax: 10),
                    AIEvaluationNodeSpec(kind: "grade", name: "Prueba final", variable: "E", scaleMax: 10, isFinalExam: true),
                ]
            ),
            on: &record,
            session: .ordinary
        )

        #expect(record.entries["Laboratorio"]?.value == 9)
        #expect(record.entries["Prácticas"] == nil)
        #expect(record.entries["Examen"] == nil)

        // Single-step undo restores original tree and both grades.
        library.update(record)
        library.update(before)
        let restored = try #require(library.record(id: subjectID))
        #expect(restored.entries["Prácticas"]?.value == 9)
        #expect(restored.entries["Examen"]?.value == 7)
    }

    @MainActor @Test func addItemResolvesSiblingMinimumAndSetEvaluationPreservesRenamedBonus() throws {
        let library = Self.makeLibrary()
        let root = Node.group(Group(
            name: "Redes",
            combination: .weightedAverage,
            children: [
                WeightedChild(weight: 0.4, node: .grade(Grade(name: "Prácticas"))),
                WeightedChild(weight: 0.6, node: .grade(Grade(name: "Examen", isFinalExam: true))),
            ]
        ))
        let subjectID = library.addSubject(Subject(name: "Redes", ectsCredits: 6, root: root), year: 2, term: 3)
        var record = try #require(library.record(id: subjectID))

        // Adding a new grade with weight_goes_to targeting an existing sibling must resolve cleanly.
        try AIEvaluationEditing.addItem(
            AIAddItemSpec(
                parentID: "root",
                parentName: "Redes",
                item: AIEvaluationNodeSpec(
                    kind: "grade",
                    name: "Parcial",
                    weight: 0.2,
                    minimum: AIMinimumSpec(threshold: 4, consequence: "weight_goes_to", target: "Examen")
                ),
                siblingWeights: ["Prácticas": 0.3, "Examen": 0.5]
            ),
            on: &record,
            session: .ordinary
        )

        let added = try #require(record.subject.root.asGroup?.children.first { $0.node.title == "Parcial" })
        let examID = try #require(record.subject.root.asGroup?.children.first { $0.node.title == "Examen" }?.id)
        #expect(added.node.asGrade?.minimum == Minimum(threshold: 4, consequence: .weightGoesTo(examID)))

        // Adding a bonus, entering a grade, then renaming it in setEvaluation preserves the grade.
        try AIEvaluationEditing.addItem(
            AIAddItemSpec(
                parentID: "root",
                parentName: "Redes",
                item: AIEvaluationNodeSpec(kind: "bonus", name: "Extra", weight: 0, scaleMax: 1, parentCap: 10),
                siblingWeights: nil
            ),
            on: &record,
            session: .ordinary
        )
        library.update(record)
        library.setEntry(GradeEntry(value: 0.8, outOf: 1), forLeaf: "Extra", in: subjectID, session: .ordinary)

        let snap = library.aiSnapshot(now: ScheduleTests.day(11, 1))
        let subj = try #require(snap.courses.flatMap(\.subjects).first { $0.id == subjectID })
        let bonusID = try #require(subj.ordinary.evaluation.children?.first { $0.kind == "bonus" }?.id)
        let examSnapID = try #require(subj.ordinary.evaluation.children?.first { $0.name == "Examen" }?.id)

        var updated = try #require(library.record(id: subjectID))
        try AIEvaluationEditing.setEvaluation(
            AIEvaluationNodeSpec(
                kind: "group",
                name: "Redes",
                combination: "weightedAverage",
                children: [
                    AIEvaluationNodeSpec(id: examSnapID, kind: "grade", name: "Examen", weight: 1.0, isFinalExam: true),
                    AIEvaluationNodeSpec(id: bonusID, kind: "bonus", name: "Participación", weight: 0, scaleMax: 1, parentCap: 10),
                ]
            ),
            on: &updated,
            session: .ordinary
        )
        #expect(updated.entries["Participación"]?.value == 0.8)
        #expect(updated.entries["Extra"] == nil)
    }
}
