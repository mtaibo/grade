import Engine
import Foundation

/// Takes one change to a subject back without losing what was done to it afterwards: it works out
/// which fields that change touched and puts back only those.
enum RecordUndo {
    /// The subject as it is now minus the change that took it from `before` to `after`; `nil` when
    /// something it touched has been edited since, so undoing it means losing that.
    static func undo(before: SubjectRecord, after: SubjectRecord, current: SubjectRecord) -> SubjectRecord? {
        guard let old = fields(before), let new = fields(after), let now = fields(current),
              let merged = merge(old, new, now, depth: 0),
              let data = try? JSONSerialization.data(withJSONObject: merged),
              let record = try? Library.fileDecoder.decode(SubjectRecord.self, from: data) else { return nil }
        // A grade given since then to a part this takes away would be left out of sight.
        guard strayEntries(record).isSubset(of: strayEntries(current)) else { return nil }
        return record
    }

    private static func fields(_ record: SubjectRecord) -> [String: Any]? {
        guard let data = try? Library.fileEncoder.encode(record) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// Field by field, and grade by grade within the entries. The evaluation goes whole: half of
    /// one and half of another could add up to anything.
    private static func merge(_ before: [String: Any], _ after: [String: Any], _ current: [String: Any], depth: Int) -> [String: Any]? {
        var result = current
        for key in Set(before.keys).union(after.keys) {
            let (old, new, now) = (before[key], after[key], current[key])
            if same(old, new) { continue }
            if same(new, now) {
                result[key] = old
            } else if depth == 0, key.lowercased().hasSuffix("entries"),
                      let old = old as? [String: Any], let new = new as? [String: Any], let now = now as? [String: Any],
                      let merged = merge(old, new, now, depth: 1) {
                result[key] = merged
            } else {
                return nil
            }
        }
        return result
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        switch (a, b) {
        case (nil, nil): true
        case let (a?, b?): (a as AnyObject).isEqual(b)
        default: false
        }
    }

    private static func strayEntries(_ record: SubjectRecord) -> Set<String> {
        let names = Set(record.subject.root.allLeafNames() + (record.extraordinaryRoot?.allLeafNames() ?? []))
        return Set(record.entries.keys).union(record.extraordinaryEntries.keys).subtracting(names)
    }
}
