import Engine
import Foundation
import Testing
@testable import AppModel

/// Changes an AI asked for, as the server sends them.
@MainActor struct AIOperationTests {
    private static func makeLibrary() -> Library {
        let dir = URL.temporaryDirectory.appending(path: "grade-ai-operations-\(UUID().uuidString)")
        return Library(fileURL: dir.appending(path: "library.json"))
    }

    private static func operation(_ tool: String, _ args: String, id: String = UUID().uuidString.lowercased()) throws -> AIOperation {
        let json = #"{"id":"\#(id)","tool":"\#(tool)","args":\#(args),"summary":"Un cambio","clientName":"IA","createdAt":1}"#
        return try JSONDecoder().decode(AIOperation.self, from: Data(json.utf8))
    }

    private static let labID = UUID()
    private static let examID = UUID()

    /// «Redes»: 40 % labs and 60 % final exam.
    private static func addNetworks(to library: Library, lab: Grade = Grade(name: "Prácticas")) -> UUID {
        library.addSubject(Subject(name: "Redes", ectsCredits: 6, root: .group(Group(
            name: "Redes", combination: .weightedAverage, children: [
                WeightedChild(id: labID, weight: 0.4, node: .grade(lab)),
                WeightedChild(id: examID, weight: 0.6, node: .grade(Grade(name: "Examen", isFinalExam: true))),
            ]
        ))), year: 1, term: 1)
    }

    @Test func aSubjectIsAddedOnceAndLaterChangesPointAtIt() throws {
        let library = Self.makeLibrary()
        let id = UUID().uuidString.lowercased()
        let add = try Self.operation("add_subject", #"{"name":"Redes","year":2,"term":3,"credits":6,"items":[{"name":"Examen","weight":1,"kind":null,"finalExam":true}]}"#, id: id)
        let undo = try #require(try library.apply(add))
        #expect(undo.first?.recordID == UUID(uuidString: id))
        // Another device applied it first and iCloud brought it: nothing more to do.
        #expect(try library.apply(add) == nil)
        #expect(library.courses.flatMap(\.subjects).count { $0.subject.name == "Redes" } == 1)

        _ = try library.apply(Self.operation("set_grade", #"{"subjectID":"\#(id)","item":"Examen","value":7.5,"outOf":10,"sitting":"ordinary"}"#))
        #expect(library.record(id: try #require(UUID(uuidString: id)))?.entries["Examen"]?.value == 7.5)
    }

    @Test func anItemIsAddedAndRemovedOnce() throws {
        let library = Self.makeLibrary()
        let id = Self.addNetworks(to: library)
        let test = UUID().uuidString
        let add = try Self.operation("add_item", #"{"subjectID":"\#(id)","sitting":"ordinary","addItem":{"parentID":"root","parentName":"Redes","item":{"id":"\#(test)","kind":"grade","name":"Test","weight":0.2},"siblingWeights":{"\#(Self.labID)":0.32,"\#(Self.examID)":0.48}}}"#)
        #expect(try library.apply(add) != nil)
        #expect(try library.apply(add) == nil)
        let remove = try Self.operation("remove_item", #"{"subjectID":"\#(id)","sitting":"ordinary","removeItem":{"itemID":"\#(test)","itemName":"Test","siblingWeights":{"\#(Self.labID)":0.4,"\#(Self.examID)":0.6}}}"#)
        #expect(try library.apply(remove) != nil)
        #expect(try library.apply(remove) == nil)
        #expect(library.record(id: id)?.subject.root.allLeafNames() == ["Prácticas", "Examen"])
    }

    @Test func aChangeThatNoLongerFitsFailsWithoutTouchingAnything() throws {
        let library = Self.makeLibrary()
        let id = Self.addNetworks(to: library)
        let before = library.record(id: id)
        for (tool, args) in [
            // Renamed or removed by the user meanwhile.
            ("set_grade", #"{"subjectID":"\#(id)","item":"Test","value":7,"outOf":10}"#),
            ("set_grade", #"{"subjectID":"\#(id)","item":"Examen","value":7,"outOf":0}"#),
            // Unreadable isn't the same as empty, which clears the grade.
            ("set_grade", #"{"subjectID":"\#(id)","item":"Examen","value":"siete","outOf":10}"#),
            ("set_date", #"{"subjectID":"\#(id)","item":"Test","date":"2027-01-14T10:00"}"#),
            ("set_date", #"{"subjectID":"\#(id)","date":"T"}"#),
            ("set_notes", #"{"subjectID":"\#(id)"}"#),
            ("set_notes", #"{"subjectID":"\#(UUID())","text":"Hola"}"#),
            ("fly", "{}"),
        ] {
            #expect(throws: AIChangeError.self, "\(tool) \(args)") { try library.apply(Self.operation(tool, args)) }
        }
        #expect(library.record(id: id) == before)
    }

    @Test func theFinalExamsDateGoesToItsSitting() throws {
        let library = Self.makeLibrary()
        let id = Self.addNetworks(to: library)
        _ = try library.apply(Self.operation("set_date", #"{"subjectID":"\#(id)","item":"Examen","date":"2027-01-14T10:00","end":"2027-01-14T12:30","sitting":"ordinary"}"#))
        let record = try #require(library.record(id: id))
        let start = try #require(record.ordinaryExamDate)
        #expect(record.ordinaryExamEndDate?.timeIntervalSince(start) == 2.5 * 3600)
        #expect(Calendar.current.component(.hour, from: start) == 10)
        _ = try library.apply(Self.operation("set_date", #"{"subjectID":"\#(id)","item":"Examen","date":null,"end":null,"sitting":"ordinary"}"#))
        #expect(library.record(id: id)?.ordinaryExamDate == nil)
        #expect(library.record(id: id)?.ordinaryExamEndDate == nil)
    }

    /// Notes from older versions have no id: the AI only saw where they are.
    @Test func notesWithoutAnIDAreFoundByTheirPlace() throws {
        let library = Self.makeLibrary()
        let formula = Formula(
            name: "Nota", expression: try Engine.Expression.parse("P + E", variables: ["P", "E"]),
            variables: ["P": .grade(Grade(name: "Prácticas", scaleMax: 3)), "E": .grade(Grade(name: "Examen", scaleMax: 7))]
        )
        let id = library.addSubject(Subject(name: "Física", ectsCredits: 6, root: .formula(formula)), year: 1, term: 1)
        library.setEntry(GradeEntry(value: 2, outOf: 3), forLeaf: "Prácticas", in: id, session: .ordinary)
        let read = try #require(library.aiSnapshot().courses.flatMap(\.subjects).first?.ordinary.evaluation.children?.first { $0.name == "Prácticas" })
        #expect(read.id == "root/var:P")

        _ = try library.apply(Self.operation("update_item", #"{"subjectID":"\#(id)","updateItem":{"itemID":"root/var:P","itemName":"Prácticas","name":"Laboratorio"}}"#))
        #expect(library.record(id: id)?.entries["Laboratorio"]?.value == 2)
        // It has an id of its own now, and its old place still finds it.
        _ = try library.apply(Self.operation("set_evaluation", #"{"subjectID":"\#(id)","evaluation":{"kind":"group","name":"Nota","combination":"weightedAverage","children":[{"id":"root/var:P","kind":"grade","name":"Lab","weight":0.3},{"kind":"grade","name":"Final","weight":0.7}]}}"#))
        #expect(library.record(id: id)?.entries["Lab"]?.value == 2)
    }

    @Test func anUnrelatedSectionThatWasOffDoesNotStopAChange() throws {
        let library = Self.makeLibrary()
        let test = UUID()
        let off = UUID()
        let id = library.addSubject(Subject(name: "Redes", ectsCredits: 6, root: .group(Group(
            name: "Redes", combination: .weightedAverage, children: [
                WeightedChild(id: off, weight: 0.5, node: .group(Group(name: "Prácticas", combination: .weightedAverage, children: [
                    WeightedChild(id: test, weight: 0.5, node: .grade(Grade(name: "P1"))),
                ]))),
                WeightedChild(weight: 0.5, node: .grade(Grade(name: "Examen", isFinalExam: true))),
            ]
        ))), year: 1, term: 1)
        _ = try library.apply(Self.operation("update_item", #"{"subjectID":"\#(id)","updateItem":{"itemName":"Examen","name":"Final"}}"#))
        #expect(library.record(id: id)?.subject.root.leaf(named: "Final") != nil)
        // Touching it and leaving it off is still refused.
        #expect(throws: AIChangeError.self) {
            try library.apply(Self.operation("update_item", #"{"subjectID":"\#(id)","updateItem":{"itemID":"\#(test)","weight":0.7}}"#))
        }
    }

    @Test func aNewEvaluationKeepsHowEachGradeIsTyped() throws {
        let library = Self.makeLibrary()
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let id = Self.addNetworks(to: library, lab: Grade(name: "Prácticas", date: day, inputStyle: .percent))
        _ = try library.apply(Self.operation("set_evaluation", #"{"subjectID":"\#(id)","evaluation":{"kind":"group","name":"Redes","children":[{"id":"\#(Self.labID)","kind":"grade","name":"Lab","weight":0.5},{"id":"\#(Self.examID)","kind":"grade","name":"Examen","weight":0.5,"isFinalExam":true}]}}"#))
        let lab = library.record(id: id)?.subject.root.leaf(named: "Lab")?.asGrade
        #expect(lab?.inputStyle == .percent)
        #expect(lab?.date == day)
    }

    @Test func aGradeThatComesBackWithoutItsIDStaysWithItsName() throws {
        let library = Self.makeLibrary()
        let id = Self.addNetworks(to: library)
        library.setEntry(GradeEntry(value: 7, outOf: 10), forLeaf: "Examen", in: id, session: .ordinary)
        library.setEntry(GradeEntry(value: 5, outOf: 10), forLeaf: "Prácticas", in: id, session: .ordinary)
        // «Prácticas» moves to the item with its id, so the new one with its name starts empty.
        _ = try library.apply(Self.operation("set_evaluation", #"{"subjectID":"\#(id)","evaluation":{"kind":"group","name":"Redes","children":[{"kind":"grade","name":"Examen","weight":0.5},{"id":"\#(Self.labID)","kind":"grade","name":"Lab","weight":0.3},{"kind":"grade","name":"Prácticas","weight":0.2}]}}"#))
        let entries = try #require(library.record(id: id)).entries
        #expect(entries.mapValues(\.value) == ["Examen": 7, "Lab": 5])
    }

    @Test func renamingABonusInOneSittingLeavesTheOtherAlone() throws {
        let library = Self.makeLibrary()
        let id = Self.addNetworks(to: library)
        var record = try #require(library.record(id: id))
        var group = try #require(record.subject.root.asGroup)
        let bonus = UUID()
        group.children.append(WeightedChild(id: bonus, weight: 0, node: .bonus(Bonus(name: "Extra", scaleMax: 1, parentCap: 10))))
        record.subject.root = .group(group)
        record.extraordinaryRoot = .group(group)
        record.entries["Extra"] = GradeEntry(value: 0.5, outOf: 1)
        record.extraordinaryEntries["Extra"] = GradeEntry(value: 0.8, outOf: 1)
        library.update(record)

        _ = try library.apply(Self.operation("update_item", #"{"subjectID":"\#(id)","sitting":"extraordinary","updateItem":{"itemID":"\#(bonus)","name":"Participación"}}"#))
        var after = try #require(library.record(id: id))
        #expect(after.entries["Extra"]?.value == 0.5)
        #expect(after.extraordinaryEntries["Participación"]?.value == 0.8)

        _ = try library.apply(Self.operation("update_item", #"{"subjectID":"\#(id)","sitting":"ordinary","updateItem":{"itemID":"\#(bonus)","name":"Asistencia"}}"#))
        after = try #require(library.record(id: id))
        #expect(after.entries["Asistencia"]?.value == 0.5)
        #expect(after.extraordinaryEntries["Participación"]?.value == 0.8)
    }

    @Test func anExamDateInItsOwnExtraordinaryTreeGoesToThatSitting() throws {
        var record = SubjectRecord(subject: Subject(name: "Redes", ectsCredits: 6, root: .grade(Grade(name: "Examen", isFinalExam: true))))
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        record.extraordinaryRoot = .grade(Grade(name: "Examen", isFinalExam: true, date: day, endDate: day.addingTimeInterval(3600)))
        record.moveExamGradeDates()
        #expect(record.ordinaryExamDate == nil)
        #expect(record.extraordinaryExamDate == day)
        #expect(record.extraordinaryExamEndDate == day.addingTimeInterval(3600))
        #expect(record.extraordinaryRoot?.asGrade?.date == nil)
    }

    @Test func theSnapshotSaysWhatTheServerNeedsAndSpeaksSpanish() throws {
        let library = Self.makeLibrary()
        let id = Self.addNetworks(to: library, lab: Grade(name: "Prácticas", minimum: Minimum(threshold: 4.5, consequence: .fails)))
        library.setEntry(GradeEntry(value: 7, outOf: 10), forLeaf: "Prácticas", in: id, session: .ordinary)
        let snapshot = library.aiSnapshot()
        let subject = try #require(snapshot.courses.flatMap(\.subjects).first)
        #expect(snapshot.chainsChanges == true)
        #expect(subject.hasOwnExtraordinary == false)
        #expect(subject.ordinary.verdict == "Necesitas un 3,7 de media")
        #expect(subject.ordinary.evaluation.children?.first?.minimum == "≥ 4,5 (si no llega, suspende la asignatura)")
    }
}
