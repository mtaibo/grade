import Engine
import Foundation
import Testing
@testable import AppModel

struct AISnapshotTests {
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Madrid")!
        return calendar
    }

    static func day(_ month: Int, _ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    @MainActor private static func makeLibrary() -> Library {
        let dir = URL.temporaryDirectory.appending(path: "grade-ai-snapshot-tests-\(UUID().uuidString)")
        return Library(fileURL: dir.appending(path: "library.json"))
    }

    @MainActor @Test func encodesSubjectsProgressFormulaAndExtraordinaryCarryOver() throws {
        let library = Self.makeLibrary()
        var degree = DegreeSettings()
        degree.name = "Ingeniería Informática"
        degree.institution = "UDC"
        library.updateDegree(degree)

        let statsID = library.addSubject(.estadistica, year: 2, term: 3)
        library.setEntry(GradeEntry(value: 1.5, outOf: 2), forLeaf: "Prácticas de laboratorio", in: statsID, session: .ordinary)
        library.setEntry(GradeEntry(value: 1.6, outOf: 2), forLeaf: "Controles (temas 1 y 2)", in: statsID, session: .ordinary)
        library.setAnnotations("Traer tabla normal", in: statsID)
        let examDate = Self.day(1, 20)
        library.setExamDate(examDate, for: .ordinary, in: statsID)

        let ecID = library.addSubject(.estructuraComputadores, year: 1, term: 2)
        library.setEntry(GradeEntry(value: 8, outOf: 10), forLeaf: "Prácticas de laboratorio", in: ecID, session: .ordinary)
        library.setEntry(GradeEntry(value: 7, outOf: 10), forLeaf: "Prueba 1", in: ecID, session: .ordinary)
        library.setEntry(GradeEntry(value: 7, outOf: 10), forLeaf: "Prueba 2", in: ecID, session: .ordinary)
        library.setEntry(GradeEntry(value: 6, outOf: 10), forLeaf: "Prueba objetiva", in: ecID, session: .ordinary)

        let now = Self.day(1, 10)
        let snapshot = library.aiSnapshot(now: now)

        #expect(snapshot.version == AISnapshot.currentVersion)
        #expect(snapshot.study.name == "Ingeniería Informática")
        #expect(snapshot.study.institution == "UDC")
        #expect(snapshot.courses.count == 2)

        // Completed subject feeds the record; in-progress subject does not.
        #expect(snapshot.record.completedCount == 1)
        #expect(snapshot.record.passedCount == 1)
        #expect(snapshot.record.passedCredits == 6)
        #expect(snapshot.record.totalCredits == 12)
        #expect(snapshot.record.average != nil)

        let stats = try #require(snapshot.courses.flatMap(\.subjects).first { $0.id == statsID })
        #expect(stats.year == 2)
        #expect(stats.term == 3)
        #expect(stats.relativeTerm == 1)
        #expect(stats.termLabel == "1º Cuatrimestre")
        #expect(stats.annotations == "Traer tabla normal")
        #expect(stats.ordinary.status == "possible")
        #expect(stats.ordinary.neededAverage != nil)
        #expect(stats.ordinary.examDate == examDate)
        #expect(stats.ordinary.evaluation.kind == "formula")
        #expect(stats.ordinary.evaluation.expression?.contains("P") == true)
        #expect(stats.ordinary.evaluation.children?.map(\.variable) == ["P", "C", "F"])

        // Extraordinary sitting carries over non-recoverable labs and marks them locked.
        let extra = try #require(stats.extraordinary)
        let extraLabs = try #require(extra.evaluation.children?.first { $0.variable == "P" })
        #expect(extraLabs.grade?.carriedOver == true)
        #expect(extraLabs.grade?.locked == true)
        #expect(extraLabs.grade?.value == 1.5)

        // ISO-8601 JSON round trip.
        let data = try AISnapshot.encoder.encode(snapshot)
        let json = try #require(String(data: data, encoding: .utf8))
        #expect(json.contains("\"generatedAt\":\"2026-01-"))
        let decoded = try AISnapshot.decoder.decode(AISnapshot.self, from: data)
        #expect(decoded == snapshot)
    }

    @MainActor @Test func resolvesSiblingNamesInMinimumsAndAbsorption() throws {
        let library = Self.makeLibrary()
        let examChildID = UUID()
        let root = Node.group(Group(
            name: "Nota final",
            combination: .weightedAverage,
            children: [
                WeightedChild(
                    weight: 0.4,
                    node: .grade(Grade(
                        name: "Prácticas",
                        minimum: Minimum(threshold: 4, consequence: .weightGoesTo(examChildID))
                    )),
                    absorbedBy: examChildID
                ),
                WeightedChild(
                    id: examChildID,
                    weight: 0.6,
                    node: .grade(Grade(name: "Examen final", isFinalExam: true))
                ),
            ]
        ))
        let subjectID = library.addSubject(Subject(name: "Sistemas", ectsCredits: 6, root: root), year: 2, term: 3)
        let snapshot = library.aiSnapshot(now: Self.day(11, 1))
        let subject = try #require(snapshot.courses.flatMap(\.subjects).first { $0.id == subjectID })
        let labs = try #require(subject.ordinary.evaluation.children?.first { $0.name == "Prácticas" })
        #expect(labs.absorbedBy == "Examen final")
        #expect(labs.minimum?.contains("Examen final") == true)
    }

    @MainActor @Test func includesDatesAndArchives() throws {
        let library = Self.makeLibrary()
        let archived = Subject(name: "Física", ectsCredits: 6, root: .group(Group(name: "Física", combination: .weightedAverage, children: [
            WeightedChild(weight: 0.4, node: .grade(Grade(name: "Práctica", category: .work, date: Self.day(11, 20, hour: 23)))),
            WeightedChild(weight: 0.6, node: .grade(Grade(name: "Examen", isFinalExam: true))),
        ])))
        _ = library.addSubject(archived, year: 1, term: 1)
        library.archiveCurrentStudy()

        let labID = UUID()
        let current = Subject(name: "Redes", ectsCredits: 6, root: .group(Group(name: "Redes", combination: .weightedAverage, children: [
            WeightedChild(weight: 0.3, node: .grade(Grade(id: labID, name: "Práctica 1", category: .work, date: Self.day(12, 18, hour: 23)))),
            WeightedChild(weight: 0.7, node: .grade(Grade(name: "Examen", isFinalExam: true))),
        ])))
        let currentID = library.addSubject(current, year: 2, term: 3)
        library.setExamDate(Self.day(1, 15, hour: 9), for: .ordinary, in: currentID)
        library.setEntry(GradeEntry(value: 8, outOf: 10), forLeaf: "Práctica 1", in: currentID, session: .ordinary)

        let snapshot = library.aiSnapshot(now: Self.day(12, 10))
        // Only the current study's dates, sorted, with the app's alert keys as ids.
        #expect(snapshot.dates.map(\.kind) == ["exam", "work"])
        #expect(snapshot.dates[0].id == "\(currentID.uuidString)/exam.ordinary")
        #expect(snapshot.dates[0].title == "Examen · Ordinaria")
        #expect(snapshot.dates[0].isGraded == false)
        #expect(snapshot.dates[1].id == "\(currentID.uuidString)/grade.\(labID.uuidString)")
        #expect(snapshot.dates[1].isGraded == true)
        #expect(snapshot.archives.count == 1)
        #expect(snapshot.archives[0].subjectCount == 1)
    }
}
