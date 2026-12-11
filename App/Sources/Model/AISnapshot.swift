import Engine
import Foundation

/// A precomputed, read-only projection of the library pushed to the remote MCP worker when the
/// user turns on "Conectar con IA". Like `WidgetSnapshot`, every grade calculation (`SubjectProgress`,
/// `RecordSummary`) runs here in Swift so the worker never has to reimplement `Engine`.
struct AISnapshot: Codable, Equatable, Sendable {
    static let currentVersion = 1

    var version: Int = currentVersion
    var generatedAt: Date
    var hasStudy: Bool
    var study: Study
    var record: Record
    var courses: [CourseSummary]
    var dates: [DateItem]
    var archives: [ArchiveSummary]

    nonisolated static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        encoder.outputFormatting = .sortedKeys
        return encoder
    }

    nonisolated static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return decoder
    }

    struct Study: Codable, Equatable, Sendable {
        var name: String
        var institution: String
        var studyType: String
        var years: Int
        var termsPerYear: Int
        var termName: String
        var yearName: String
        var usesCredits: Bool
    }

    struct Record: Codable, Equatable, Sendable {
        var average: Double?
        var passedCredits: Double
        var totalCredits: Double
        var completedCount: Int
        var passedCount: Int
        var totalCount: Int
        var usesCredits: Bool
        var byYear: [YearRecord]
    }

    struct YearRecord: Codable, Equatable, Sendable {
        var year: Int
        var label: String
        var average: Double?
        var passedCredits: Double
        var totalCredits: Double
        var completedCount: Int
        var passedCount: Int
        var totalCount: Int
    }

    struct CourseSummary: Codable, Equatable, Sendable {
        var year: Int
        var label: String
        var subjects: [SubjectItem]
    }

    struct SubjectItem: Codable, Equatable, Sendable, Identifiable {
        var id: UUID
        var name: String
        var year: Int
        var yearLabel: String
        /// Degree-wide term number, or `nil` for year-long subjects.
        var term: Int?
        /// Term within the year (1..termsPerYear), or `nil` for year-long subjects.
        var relativeTerm: Int?
        var termLabel: String
        var ectsCredits: Double
        var isPerTerm: Bool
        var isSingleGrade: Bool
        var isUndecided: Bool
        var rounding: String
        var hasHonors: Bool
        var annotations: String
        /// "ordinary" or "extraordinary".
        var activeSession: String
        var ordinary: Sitting
        var extraordinary: Sitting?
    }

    struct Sitting: Codable, Equatable, Sendable {
        /// "ordinary" or "extraordinary".
        var session: String
        var label: String
        var examDate: Date?
        var examEndDate: Date?
        var isNotPresented: Bool
        var worst: Double
        var best: Double
        var threshold: Double
        /// "guaranteed", "possible" or "impossible".
        var status: String
        var neededAverage: Double?
        var enteredCount: Int
        var leafCount: Int
        var isComplete: Bool
        var verdict: String
        var evaluation: EvaluationNode
    }

    struct EnteredGrade: Codable, Equatable, Sendable {
        var value: Double
        var outOf: Double
        var normalized: Double
        var letter: String?
        var carriedOver: Bool
        var locked: Bool
    }

    /// A readable projection of `Engine.Node`, with sibling references resolved to names and
    /// entered grades attached directly to their leaves.
    struct EvaluationNode: Codable, Equatable, Sendable {
        /// "grade", "group", "alternatives", "bonus", "requirement" or "formula".
        var kind: String
        var name: String
        var weight: Double?
        var absorbedBy: String?
        /// Variable symbol when this node sits inside a `Formula`.
        var variable: String?
        var combination: String?
        var scaleMax: Double?
        var isFinalExam: Bool?
        var category: String?
        var date: Date?
        var endDate: Date?
        var grade: EnteredGrade?
        var minimum: String?
        var recovery: String?
        var expression: String?
        var description: String?
        var pickBest: Bool?
        var selectedBranch: Int?
        var parentCap: Double?
        var children: [EvaluationNode]?
    }

    struct DateItem: Codable, Equatable, Sendable, Identifiable {
        var id: String
        var subjectID: UUID
        var subjectName: String
        var year: Int
        var termLabel: String
        var title: String
        var date: Date
        var endDate: Date?
        /// "exam", "quiz", "work" or "other".
        var kind: String
        var isGraded: Bool
    }

    struct ArchiveSummary: Codable, Equatable, Sendable, Identifiable {
        var id: UUID
        var name: String
        var institution: String
        var studyType: String
        var archivedAt: Date
        var average: Double?
        var passedCredits: Double
        var totalCredits: Double
        var subjectCount: Int
        var subjects: [ArchivedSubject]
    }

    struct ArchivedSubject: Codable, Equatable, Sendable {
        var name: String
        var year: Int
        var ectsCredits: Double
        var grade: Double?
        var status: String
        var hasHonors: Bool
        var isNotPresented: Bool
    }
}

extension Library {
    /// Builds the complete AI snapshot for the current state of the library.
    func aiSnapshot(now: Date = .now) -> AISnapshot {
        let summary = RecordSummary(courses, degree: degree)
        let study = AISnapshot.Study(
            name: degree.displayName,
            institution: degree.institution,
            studyType: degree.studyType.label,
            years: degree.years,
            termsPerYear: degree.termsPerYear,
            termName: degree.termName,
            yearName: degree.yearName,
            usesCredits: degree.usesCredits
        )

        let byYear = courses.map { course -> AISnapshot.YearRecord in
            let completed = course.subjects.filter { summary.progress(of: $0).isComplete }
            let passed = completed.filter { summary.progress(of: $0).status == .guaranteed }
            return AISnapshot.YearRecord(
                year: course.year,
                label: course.name(in: degree),
                average: summary.average(of: course.subjects),
                passedCredits: passed.reduce(0) { $0 + $1.subject.ectsCredits },
                totalCredits: course.subjects.reduce(0) { $0 + $1.subject.ectsCredits },
                completedCount: completed.count,
                passedCount: passed.count,
                totalCount: course.subjects.count
            )
        }

        let completedAll = summary.subjects.filter { summary.progress(of: $0).isComplete }
        let recordSummary = AISnapshot.Record(
            average: summary.average,
            passedCredits: summary.passedCredits,
            totalCredits: summary.totalCredits,
            completedCount: completedAll.count,
            passedCount: summary.passed.count,
            totalCount: summary.subjects.count,
            usesCredits: degree.usesCredits,
            byYear: byYear
        )

        let courseSummaries = courses.map { course -> AISnapshot.CourseSummary in
            let yearLabel = degree.yearLabel(course.year)
            let subjects = course.subjects.map { record -> AISnapshot.SubjectItem in
                let termLabel = record.term.map(degree.termLabel) ?? "Anual"
                let relativeTerm = record.term.map(degree.relativeTerm)
                let ordinary = Self.aiSitting(for: record, session: .ordinary)
                let extraordinary = record.isSingleGrade ? nil : Self.aiSitting(for: record, session: .extraordinary)
                return AISnapshot.SubjectItem(
                    id: record.id,
                    name: record.subject.name,
                    year: course.year,
                    yearLabel: yearLabel,
                    term: record.term,
                    relativeTerm: relativeTerm,
                    termLabel: termLabel,
                    ectsCredits: record.subject.ectsCredits,
                    isPerTerm: record.isPerTerm,
                    isSingleGrade: record.isSingleGrade,
                    isUndecided: record.isUndecided,
                    rounding: record.rounding.label,
                    hasHonors: record.hasHonors,
                    annotations: record.annotations,
                    activeSession: record.activeSession.rawValue,
                    ordinary: ordinary,
                    extraordinary: extraordinary
                )
            }
            return AISnapshot.CourseSummary(year: course.year, label: yearLabel, subjects: subjects)
        }

        let dates = courses.flatMap { course in
            course.subjects.flatMap { record -> [AISnapshot.DateItem] in
                let termLabel = record.term.map(degree.termLabel) ?? "Anual"
                return record.aiDates.map { item in
                    AISnapshot.DateItem(
                        id: "\(record.id.uuidString)/\(item.key)",
                        subjectID: record.id,
                        subjectName: record.subject.name,
                        year: course.year,
                        termLabel: termLabel,
                        title: item.title,
                        date: item.date,
                        endDate: item.end,
                        kind: item.kind.rawValue,
                        isGraded: item.isGraded
                    )
                }
            }
        }
        .sorted { ($0.date, $0.id) < ($1.date, $1.id) }


        let archiveSummaries = archives.map { archive -> AISnapshot.ArchiveSummary in
            let archiveRecord = RecordSummary(archive.courses, degree: archive.degree)
            let subjects = archive.courses.flatMap { course in
                course.subjects.map { record -> AISnapshot.ArchivedSubject in
                    let progress = archiveRecord.progress(of: record)
                    return AISnapshot.ArchivedSubject(
                        name: record.subject.name,
                        year: course.year,
                        ectsCredits: record.subject.ectsCredits,
                        grade: progress.isComplete ? progress.worst : nil,
                        status: Self.statusName(progress.status),
                        hasHonors: progress.hasHonors,
                        isNotPresented: progress.isNotPresented
                    )
                }
            }
            return AISnapshot.ArchiveSummary(
                id: archive.id,
                name: archive.degree.displayName,
                institution: archive.degree.institution,
                studyType: archive.degree.studyType.label,
                archivedAt: archive.archivedAt,
                average: archiveRecord.average,
                passedCredits: archiveRecord.passedCredits,
                totalCredits: archiveRecord.totalCredits,
                subjectCount: subjects.count,
                subjects: subjects
            )
        }

        return AISnapshot(
            generatedAt: now,
            hasStudy: hasStudy,
            study: study,
            record: recordSummary,
            courses: courseSummaries,
            dates: dates,
            archives: archiveSummaries
        )
    }

    private static func aiSitting(for record: SubjectRecord, session: Convocatoria) -> AISnapshot.Sitting {
        let progress = SubjectProgress(record, session: session)
        let root = record.root(for: session)
        let status = statusName(progress.status)
        return AISnapshot.Sitting(
            session: session.rawValue,
            label: session.label,
            examDate: record.examDate(for: session),
            examEndDate: nil,
            isNotPresented: progress.isNotPresented,
            worst: progress.worst,
            best: progress.best,
            threshold: progress.threshold,
            status: status,
            neededAverage: progress.neededAverage,
            enteredCount: progress.enteredCount,
            leafCount: progress.leafCount,
            isComplete: progress.isComplete,
            verdict: verdictText(progress),
            evaluation: aiNode(root, in: record, session: session, siblingNames: [:])
        )
    }

    private static func aiNode(
        _ node: Node,
        in record: SubjectRecord,
        session: Convocatoria,
        siblingNames: [UUID: String],
        weight: Double? = nil,
        absorbedBy: String? = nil,
        variable: String? = nil,
        branchCondition: String? = nil
    ) -> AISnapshot.EvaluationNode {
        switch node {
        case .grade(let grade):
            let entry = record.entry(for: grade.name, in: session).map { item -> AISnapshot.EnteredGrade in
                let normalized = item.outOf > 0 ? min(max(item.value / item.outOf * grade.scaleMax, 0), grade.scaleMax) : 0
                return AISnapshot.EnteredGrade(
                    value: item.value,
                    outOf: item.outOf,
                    normalized: normalized,
                    letter: item.letter,
                    carriedOver: record.isCarriedOver(grade.name, in: session),
                    locked: session == .extraordinary && record.isLockedInExtraordinary(grade.name)
                )
            }
            return AISnapshot.EvaluationNode(
                kind: "grade",
                name: grade.name,
                weight: weight,
                absorbedBy: absorbedBy,
                variable: variable,
                scaleMax: grade.scaleMax,
                isFinalExam: grade.isFinalExam,
                category: grade.kind.rawValue,
                date: grade.date,
                endDate: nil,
                grade: entry,
                minimum: grade.minimum.map { describeMinimum($0, siblingNames: siblingNames) },
                recovery: grade.recovery.map(describeRecovery),
                description: branchCondition
            )

        case .group(let group):
            let childNames = Dictionary(group.children.map { ($0.id, $0.node.title) }) { first, _ in first }
            let children = group.children.map { child in
                aiNode(
                    child.node,
                    in: record,
                    session: session,
                    siblingNames: childNames,
                    weight: group.combination == .undecided ? nil : child.weight,
                    absorbedBy: child.absorbedBy.flatMap { childNames[$0] }
                )
            }
            return AISnapshot.EvaluationNode(
                kind: "group",
                name: group.name,
                weight: weight,
                absorbedBy: absorbedBy,
                variable: variable,
                combination: describeCombination(group.combination),
                minimum: group.minimum.map { describeMinimum($0, siblingNames: siblingNames) },
                recovery: group.recovery.map(describeRecovery),
                description: branchCondition,
                children: children
            )

        case .alternatives(let alternatives):
            let branches = alternatives.branches.map { branch in
                aiNode(
                    branch.node,
                    in: record,
                    session: session,
                    siblingNames: [:],
                    branchCondition: branch.condition
                )
            }
            return AISnapshot.EvaluationNode(
                kind: "alternatives",
                name: alternatives.name,
                weight: weight,
                absorbedBy: absorbedBy,
                variable: variable,
                minimum: alternatives.minimum.map { describeMinimum($0, siblingNames: siblingNames) },
                description: branchCondition,
                pickBest: alternatives.pickBest,
                selectedBranch: alternatives.selected,
                children: branches
            )

        case .bonus(let bonus):
            let entry = record.entry(for: bonus.name, in: session).map { item -> AISnapshot.EnteredGrade in
                let normalized = item.outOf > 0 ? min(max(item.value / item.outOf * bonus.scaleMax, 0), bonus.scaleMax) : 0
                return AISnapshot.EnteredGrade(
                    value: item.value,
                    outOf: item.outOf,
                    normalized: normalized,
                    letter: item.letter,
                    carriedOver: record.isCarriedOver(bonus.name, in: session),
                    locked: false
                )
            }
            return AISnapshot.EvaluationNode(
                kind: "bonus",
                name: bonus.name,
                weight: weight,
                absorbedBy: absorbedBy,
                variable: variable,
                scaleMax: bonus.scaleMax,
                grade: entry,
                description: branchCondition,
                parentCap: bonus.parentCap
            )

        case .requirement(let requirement):
            return AISnapshot.EvaluationNode(
                kind: "requirement",
                name: requirement.name,
                weight: weight,
                absorbedBy: absorbedBy,
                variable: variable,
                description: requirement.description
            )

        case .formula(let formula):
            let orderedNames = formula.expression.variableOrder
                + formula.variables.keys.filter { !formula.expression.variableOrder.contains($0) }.sorted()
            let children = orderedNames.compactMap { name -> AISnapshot.EvaluationNode? in
                guard let child = formula.variables[name] else { return nil }
                return aiNode(child, in: record, session: session, siblingNames: [:], variable: name)
            }
            return AISnapshot.EvaluationNode(
                kind: "formula",
                name: formula.name,
                weight: weight,
                absorbedBy: absorbedBy,
                variable: variable,
                minimum: formula.minimum.map { describeMinimum($0, siblingNames: siblingNames) },
                recovery: formula.recovery.map(describeRecovery),
                expression: formula.expression.source,
                description: branchCondition,
                children: children
            )
        }
    }

    private static func statusName(_ status: PassStatus) -> String {
        switch status {
        case .guaranteed: "guaranteed"
        case .possible: "possible"
        case .impossible: "impossible"
        }
    }

    private static func verdictText(_ progress: SubjectProgress) -> String {
        if progress.isNotPresented { return "No presentado" }
        if progress.isUndecided { return "Evaluación por definir" }
        if progress.isComplete { return progress.status == .impossible ? "Suspensa" : "Aprobada" }
        guard progress.enteredCount > 0 else { return "Sin notas todavía" }
        switch progress.status {
        case .guaranteed:
            return "Aprobado asegurado"
        case .impossible:
            return "Ya no llega al \(formatNumber(progress.threshold))"
        case .possible:
            guard let needed = progress.neededAverage else { return "En juego" }
            return "Necesitas un \(String(format: "%.1f", needed)) de media"
        }
    }

    private static func describeCombination(_ combination: Group.Combination) -> String {
        switch combination {
        case .weightedAverage: "weightedAverage"
        case .sum: "sum"
        case .max: "max"
        case .min: "min"
        case .bestOf(let count): "bestOf(\(count))"
        case .undecided: "undecided"
        }
    }

    private static func describeMinimum(_ minimum: Minimum, siblingNames: [UUID: String]) -> String {
        let threshold = formatNumber(minimum.threshold)
        switch minimum.consequence {
        case .doesNotAverage:
            return "≥ \(threshold) (si no llega, no hace media)"
        case .capAt(let cap):
            return "≥ \(threshold) (si no llega, limita la nota final a \(formatNumber(cap)))"
        case .fails:
            return "≥ \(threshold) (si no llega, suspende la asignatura)"
        case .voids:
            return "≥ \(threshold) (si no llega, esta parte cuenta 0)"
        case .sendsToExtraordinary:
            return "≥ \(threshold) (si no llega, va a extraordinaria)"
        case .weightGoesTo(let id):
            let target = siblingNames[id] ?? "otra parte"
            return "≥ \(threshold) (si no llega, su peso pasa a \(target))"
        case .everythingGoesTo(let id):
            let target = siblingNames[id] ?? "otra parte"
            return "≥ \(threshold) (si no llega, toda la nota depende de \(target))"
        }
    }

    private static func describeRecovery(_ recovery: Recovery) -> String {
        switch recovery {
        case .recoverableInExtraordinary: "Recuperable en extraordinaria"
        case .notRecoverable: "No recuperable (se mantiene la nota de ordinaria)"
        case .partiallyRecoverableInFinal: "Parcialmente recuperable en el final"
        case .savedForExtraordinary: "Se guarda para extraordinaria (mejorable)"
        case .savedForNextYear: "Se guarda para el curso siguiente"
        case .savedIfAtLeast(let threshold): "Se guarda si alcanza \(formatNumber(threshold))"
        }
    }

    private static func weekdayName(_ weekday: Int) -> String {
        switch weekday {
        case 1: "Domingo"
        case 2: "Lunes"
        case 3: "Martes"
        case 4: "Miércoles"
        case 5: "Jueves"
        case 6: "Viernes"
        case 7: "Sábado"
        default: "Día \(weekday)"
        }
    }

    private static func formatNumber(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded(), abs(rounded) < 1e9 { return String(Int(rounded)) }
        return String(rounded)
    }
}

/// A dated item of a subject for the AI: each sitting's exam and every other dated note of both
/// sittings' evaluations, once each. Keys match the app's alert keys ("exam.<sitting>",
/// "grade.<note id or name>"), so an item keeps its id when alerts and calendar sync arrive.
struct AIDate {
    let key: String
    let title: String
    let date: Date
    let end: Date? = nil
    let kind: GradeCategory
    let isGraded: Bool
}

extension SubjectRecord {
    var aiDates: [AIDate] {
        let trees = [subject.root] + (extraordinaryRoot.map { [$0] } ?? [])
        var seen: Set<String> = []
        let notes: [AIDate] = trees.flatMap(\.grades)
            .filter { $0.isFinalExam != true && $0.date != nil && seen.insert($0.name).inserted }
            .map { grade in
                AIDate(
                    key: "grade.\(grade.id?.uuidString ?? grade.name)",
                    title: grade.name,
                    date: grade.date ?? .distantPast,
                    kind: grade.kind,
                    isGraded: entries[grade.name] != nil || extraordinaryEntries[grade.name] != nil
                )
            }
        let examTitle = subject.root.examTitle ?? "Examen"
        let exams: [AIDate] = Convocatoria.allCases.compactMap { session in
            guard let date = examDate(for: session) else { return nil }
            let leaves = root(for: session).grades.filter { $0.isFinalExam == true }.map(\.name)
            let entries = entries(for: session)
            return AIDate(
                key: "exam.\(session.rawValue)",
                title: "\(examTitle) · \(session.label)",
                date: date,
                kind: .exam,
                isGraded: !leaves.isEmpty && leaves.allSatisfy { entries[$0] != nil }
            )
        }
        return (exams + notes).sorted { $0.date < $1.date }
    }
}
