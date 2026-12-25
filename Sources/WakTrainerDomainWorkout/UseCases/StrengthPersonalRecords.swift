import Foundation
import WakTrainerCoreModels

/// Set-level metrics, independent of workout length and set count.
public enum StrengthPersonalRecordMetric: Hashable, Sendable {
    case heaviestLoad
    case estimatedOneRepMax
    case mostBodyweightRepetitions
    case loadAtRepetitions(Int)
    case repetitionsAtLoad(Double)
}

public struct StrengthPersonalRecordEvent: Identifiable, Equatable, Sendable {
    public var id: UUID { sessionID }
    public let sessionID: UUID
    public let setID: UUID
    public let date: Date
    public let weightKilograms: Double?
    public let repetitions: Int
    public let value: Double
    /// Nil for the first documented baseline, not a record-breaking increase.
    public let previousValue: Double?

    public var improvement: Double? { previousValue.map { value - $0 } }
}

public struct StrengthPersonalRecordPeriod: Equatable, Sendable {
    public let baseline: StrengthPersonalRecordEvent?
    public let events: [StrengthPersonalRecordEvent]
    public var improvementCount: Int { events.filter { $0.previousValue != nil }.count }
    public var change: Double? {
        guard let baseline, let endpoint = events.last, endpoint.id != baseline.id else { return nil }
        return endpoint.value - baseline.value
    }
}

public struct StrengthPersonalRecordSeries: Identifiable, Equatable, Sendable {
    public var id: StrengthPersonalRecordMetric { metric }
    public let metric: StrengthPersonalRecordMetric
    /// Initial baseline followed by strict improvements, oldest first.
    public let events: [StrengthPersonalRecordEvent]
    public var best: StrengthPersonalRecordEvent? { events.last }

    /// The baseline is the last known record before the selected range, or
    /// the initial record in the range when no earlier record exists.
    public func period(since: Date? = nil) -> StrengthPersonalRecordPeriod {
        let inRange = events.filter { event in since.map { event.date >= $0 } ?? true }
        let prior = since.flatMap { boundary in events.last { $0.date < boundary } }
        return StrengthPersonalRecordPeriod(baseline: prior ?? inRange.first, events: inRange)
    }
}

public struct StrengthExercisePersonalRecords: Identifiable, Equatable, Sendable {
    public var id: StrengthProgressKey { key }
    public let key: StrengthProgressKey
    public let series: [StrengthPersonalRecordSeries]
}

/// Recalculates records from account-scoped history. No cached achievements,
/// no targets or estimates of unrecorded load; edits/deletions are reflected
/// on the next evaluation. Equipment is the recorded category, not a machine ID.
public enum StrengthPersonalRecords {
    public static func evaluate(sessions: [StoredWorkoutSession],
                                asOf: Date = Date()) -> [StrengthExercisePersonalRecords] {
        var newest: [UUID: StoredWorkoutSession] = [:]
        var conflicts = Set<UUID>()
        for entry in sessions {
            let id = entry.session.id
            if let existing = newest[id] {
                if entry.updatedAt < existing.updatedAt { continue }
                if entry.updatedAt == existing.updatedAt {
                    if entry.session != existing.session || entry.persistenceState != existing.persistenceState {
                        conflicts.insert(id)
                    }
                    continue
                }
            }
            newest[id] = entry
            conflicts.remove(id)
        }

        let completed = newest.values.compactMap { entry -> (date: Date, session: WorkoutSession)? in
            guard !conflicts.contains(entry.session.id), entry.persistenceState == .completed,
                  let end = entry.session.timing.endDate,
                  end >= entry.session.timing.startDate, end <= asOf else { return nil }
            return (date: end, session: entry.session)
        }
        // A repeated set UUID is ambiguous, even across distinct sessions.
        var counts: [UUID: Int] = [:]
        for entry in completed {
            for record in entry.session.exerciseRecords where record.kind == .strength {
                for set in record.strengthSets { counts[set.id, default: 0] += 1 }
            }
        }

        typealias Candidates = [StrengthProgressKey: [StrengthPersonalRecordMetric: Candidate]]
        var history: [StrengthProgressKey: [StrengthPersonalRecordMetric: [StrengthPersonalRecordEvent]]] = [:]
        let byDate = Dictionary(grouping: completed, by: { $0.date })
        for date in byDate.keys.sorted() {
            // When sessions have identical completion times, choose the highest
            // valid value once instead of inventing an order of achievements.
            var winners = Candidates()
            for entry in byDate[date] ?? [] {
                for record in entry.session.exerciseRecords where record.kind == .strength {
                    guard let movement = record.exerciseID,
                          !movement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          let equipment = record.strengthEquipment else { continue }
                    let key = StrengthProgressKey(exerciseID: movement, equipment: equipment)
                    for set in record.strengthSets {
                        guard counts[set.id] == 1, set.isCompleted, !set.isWarmup,
                              let reps = set.repetitions, (1...999).contains(reps) else { continue }
                        for (metric, value) in values(equipment: equipment, set: set, reps: reps) {
                            let candidate = Candidate(sessionID: entry.session.id, set: set, reps: reps, value: value)
                            if let old = winners[key]?[metric], !candidate.isPreferred(to: old) { continue }
                            winners[key, default: [:]][metric] = candidate
                        }
                    }
                }
            }
            for (key, metrics) in winners {
                for (metric, candidate) in metrics {
                    var events = history[key]?[metric] ?? []
                    let previous = events.last?.value
                    if let previous, candidate.value <= previous { continue }
                    events.append(StrengthPersonalRecordEvent(sessionID: candidate.sessionID,
                        setID: candidate.set.id, date: date, weightKilograms: candidate.set.weightKilograms,
                        repetitions: candidate.reps, value: candidate.value, previousValue: previous))
                    history[key, default: [:]][metric] = events
                }
            }
        }

        return history.map { key, metrics in
            let series = metrics.map { metric, events in
                StrengthPersonalRecordSeries(metric: metric, events: events)
            }.sorted { lhs, rhs in
                let a = order(lhs.metric)
                let b = order(rhs.metric)
                return a.category == b.category ? a.value < b.value : a.category < b.category
            }
            return StrengthExercisePersonalRecords(key: key, series: series)
        }.sorted {
            if $0.key.exerciseID != $1.key.exerciseID { return $0.key.exerciseID < $1.key.exerciseID }
            return $0.key.equipment.rawValue < $1.key.equipment.rawValue
        }
    }

    private static func values(equipment: StrengthEquipment, set: StrengthSetRecord,
                               reps: Int) -> [(StrengthPersonalRecordMetric, Double)] {
        switch equipment {
        case .bodyweight:
            guard set.weightKilograms == nil else { return [] }
            return [(.mostBodyweightRepetitions, Double(reps))]
        case .resistanceBand, .other:
            return []
        case .barbell, .dumbbell, .machine, .kettlebell, .cable:
            guard let load = set.weightKilograms, load.isFinite, load > 0 else { return [] }
            var result: [(StrengthPersonalRecordMetric, Double)] = [
                (.heaviestLoad, load), (.loadAtRepetitions(reps), load), (.repetitionsAtLoad(load), Double(reps))
            ]
            if let estimate = StrengthTrainingAnalytics.estimatedOneRepMax(weightKilograms: load, repetitions: reps) {
                result.append((.estimatedOneRepMax, estimate))
            }
            return result
        }
    }

    private static func order(_ metric: StrengthPersonalRecordMetric) -> (category: Int, value: Double) {
        switch metric {
        case .heaviestLoad: return (0, 0)
        case .estimatedOneRepMax: return (1, 0)
        case .mostBodyweightRepetitions: return (2, 0)
        case .loadAtRepetitions(let reps): return (3, Double(reps))
        case .repetitionsAtLoad(let load): return (4, load)
        }
    }

    private struct Candidate {
        let sessionID: UUID
        let set: StrengthSetRecord
        let reps: Int
        let value: Double

        func isPreferred(to old: Candidate) -> Bool {
            if value != old.value { return value > old.value }
            if sessionID != old.sessionID { return sessionID.uuidString < old.sessionID.uuidString }
            return set.id.uuidString < old.set.id.uuidString
        }
    }
}
