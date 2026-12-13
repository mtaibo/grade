import Engine
import Foundation
import Testing
@testable import AppModel

struct AISnapshotTests {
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
        let examDate = ScheduleTests.day(1, 20)
        library.setExamDate(examDate, for: .ordinary, in: statsID)

        let ecID = library.addSubject(.estructuraComputadores, year: 1, term: 2)
        library.setEntry(GradeEntry(value: 8, outOf: 10), forLeaf: "Prácticas de laboratorio", in: ecID, session: .ordinary)
        library.setEntry(GradeEntry(value: 7, outOf: 10), forLeaf: "Prueba 1", in: ecID, session: .ordinary)
        library.setEntry(GradeEntry(value: 7, outOf: 10), forLeaf: "Prueba 2", in: ecID, session: .ordinary)
        library.setEntry(GradeEntry(value: 6, outOf: 10), forLeaf: "Prueba objetiva", in: ecID, session: .ordinary)

        let now = ScheduleTests.day(1, 10)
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
        let snapshot = library.aiSnapshot(now: ScheduleTests.day(11, 1))
        let subject = try #require(snapshot.courses.flatMap(\.subjects).first { $0.id == subjectID })
        let labs = try #require(subject.ordinary.evaluation.children?.first { $0.name == "Prácticas" })
        #expect(labs.absorbedBy == "Examen final")
        #expect(labs.minimum?.contains("Examen final") == true)
    }

    @MainActor @Test func includesDatesSchedulesAndArchives() throws {
        let library = Self.makeLibrary()
        let record = AlertsTests.record()
        _ = library.addSubject(record.subject, year: 1, term: 1)
        library.archiveCurrentStudy()

        let currentID = library.addSubject(.estructuraComputadores, year: 2, term: 3)
        library.setExamDate(ScheduleTests.day(1, 15), for: .ordinary, in: currentID)

        var (schedule, algebra) = ScheduleTests.schedule()
        schedule.setOverride(
            ClassOverride(isCancelled: true, note: "Festivo local"),
            for: "\(algebra.id.uuidString)/2026-11-23"
        )
        library.saveSchedule(schedule)

        let snapshot = library.aiSnapshot(now: ScheduleTests.day(11, 10))
        #expect(snapshot.dates.count == 1)
        #expect(snapshot.dates[0].kind == "exam")
        #expect(snapshot.activeScheduleID == schedule.id)
        #expect(snapshot.schedules.count == 1)
        #expect(snapshot.schedules[0].classes.first?.weekdayName == "Lunes")
        #expect(snapshot.schedules[0].overrides.first?.classTitle == "Álgebra")
        #expect(snapshot.schedules[0].overrides.first?.day == "2026-11-23")
        #expect(snapshot.schedules[0].overrides.first?.isCancelled == true)
        #expect(snapshot.archives.count == 1)
        #expect(snapshot.archives[0].subjectCount == 1)
    }
}
