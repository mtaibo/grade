import Foundation
import Observation

/// Changes an AI asked for through «Conectar con IA» (set a grade, a date, add a
/// subject…): the server checks and queues them, and this applies them to the library the next time
/// the app runs, then reports back. Every applied change is kept in a log with what was there
/// before, so it can be undone from Conectar con IA.
@MainActor @Observable
final class AIChanges {
    struct Applied: Codable, Identifiable, Equatable {
        let id: String
        let summary: String
        let clientName: String
        let date: Date
        let undo: [AIUndo]
        /// The subject right after the change, to tell what's been edited since. Absent in older logs.
        var after: SubjectRecord?
        var isUndone = false
    }

    private(set) var log: [Applied] = []
    private(set) var isChecking = false
    /// Called after applying operations, before marking them `applied` on the server, so the
    /// uploaded snapshot already reflects every applied change (no stale reads).
    @ObservationIgnored var onApplied: (() async -> Void)?

    @ObservationIgnored private let library: Library
    @ObservationIgnored private let logURL: URL

    init(library: Library) {
        self.library = library
        let folder = URL.applicationSupportDirectory.appending(path: "AIChanges")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        logURL = folder.appending(path: "log.json")
        if let data = try? Data(contentsOf: logURL), let saved = try? JSONDecoder().decode([Applied].self, from: data) {
            log = saved
        }
    }

    /// Asks the server for changes waiting and applies them, oldest first. Returns how many went in.
    @discardableResult
    func check() async -> Int {
        guard let channel = ChannelKeychain.load(), channel.hasAI, !isChecking, !library.isWaitingForFile else { return 0 }
        isChecking = true
        defer { isChecking = false }
        var applied = 0
        // The server hands them out in batches; five are more than it lets wait.
        for _ in 0..<5 {
            guard let batch = await checkBatch() else { break }
            applied += batch
        }
        return applied
    }

    /// `nil` once there's nothing more to do now: none waiting, or the server can't be reached.
    private func checkBatch() async -> Int? {
        struct List: Decodable { let operations: [AIOperation] }
        guard let list: List = try? await GradeServer.request("GET", "/api/operations"), !list.operations.isEmpty else { return nil }
        var applied = 0
        var outcomes: [(id: String, status: String, message: String?)] = []
        for operation in list.operations {
            // Idempotency guard: if a previous poll already applied this operation locally
            // before the server ACK succeeded, acknowledge it without applying a second time.
            if log.contains(where: { $0.id == operation.id }) {
                outcomes.append((operation.id, "applied", nil))
                continue
            }
            do {
                // Another device got to it first, and iCloud has already brought it here.
                guard let undo = try library.apply(operation) else {
                    outcomes.append((operation.id, "applied", nil))
                    continue
                }
                record(Applied(
                    id: operation.id, summary: operation.summary, clientName: operation.clientName, date: .now,
                    undo: undo, after: undo.lazy.compactMap(\.recordID).first.flatMap(library.record(id:))
                ))
                outcomes.append((operation.id, "applied", nil))
                applied += 1
            } catch {
                outcomes.append((operation.id, "failed", error.message))
            }
        }
        // Publish the fresh snapshot before acknowledging `applied`, so an immediate follow-up
        // read from the AI never sees stale data.
        if applied > 0 {
            await onApplied?()
        }
        struct Body: Encodable { let status: String; let message: String? }
        var isAcknowledged = true
        for outcome in outcomes {
            do {
                try await GradeServer.send(
                    "POST", "/api/operations/\(outcome.id)",
                    body: try JSONEncoder().encode(Body(status: outcome.status, message: outcome.message))
                )
            } catch {
                // Still waiting on the server: the next look says it again, without applying it twice.
                isAcknowledged = false
            }
        }
        return isAcknowledged ? applied : nil
    }

    /// Whether undoing it would also lose something edited in that subject afterwards.
    func losesLaterEdits(_ change: Applied) -> Bool {
        change.undo.contains { step in
            guard let id = step.recordID, let current = library.record(id: id) else { return false }
            guard let after = change.after else { return true }
            if case .restoreRecord(let before) = step {
                return RecordUndo.undo(before: before, after: after, current: current) == nil
            }
            return current != after
        }
    }

    /// Takes the change back and keeps what's been edited since, unless both touched the same
    /// (`losesLaterEdits`): then the subject goes back whole to how it was.
    func undo(_ change: Applied) {
        guard let index = log.firstIndex(where: { $0.id == change.id }), !log[index].isUndone else { return }
        for step in change.undo.reversed() {
            switch step {
            case .restoreRecord(let record):
                if let current = library.record(id: record.id) {
                    let kept = change.after.flatMap { RecordUndo.undo(before: record, after: $0, current: current) }
                    library.update(kept ?? record)
                }
            case .removeRecord(let id):
                library.deleteSubject(id: id)
            case .restoreSchedule(let schedule):
                library.saveSchedule(schedule)
            case .removeSchedule(let id):
                library.deleteSchedule(id: id)
            }
        }
        log[index].isUndone = true
        save()
    }

    /// «Borrar todos los datos»: the log holds copies of the subjects it changed.
    func forgetAll() {
        log = []
        try? FileManager.default.removeItem(at: logURL)
    }

    private func record(_ change: Applied) {
        log.insert(change, at: 0)
        if log.count > 100 { log.removeLast(log.count - 100) }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(log) { try? data.write(to: logURL, options: .atomic) }
    }
}
