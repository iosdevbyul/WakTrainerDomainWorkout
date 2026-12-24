import Foundation
import WakTrainerCoreModels

/// Only the same stable movement identifier and equipment are comparable.
public struct StrengthProgressKey: Hashable, Sendable {
    public let exerciseID: String
    public let equipment: StrengthEquipment

    public init(exerciseID: String, equipment: StrengthEquipment) {
        self.exerciseID = exerciseID
        self.equipment = equipment
    }
}

public enum StrengthProgressMetric: String, CaseIterable, Hashable, Sendable {
    case maximumWeight, totalRepetitions, loggedVolume, estimatedOneRepMax
}

public struct StrengthProgressPoint: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let date: Date
    public let workingSets: Int
    public let totalRepetitions: Int?
    public let maximumWeightKilograms: Double?
    /// Sum of recorded positive external load × valid repetitions.
    /// Missing load is not treated as zero; no body mass or equipment multiplier is inferred.
    public let loggedVolumeKilograms: Double?
    public let volumeSetCount: Int
    public let estimatedOneRepMaxKilograms: Double?

    public func value(for metric: StrengthProgressMetric) -> Double? {
        switch metric {
        case .maximumWeight: return maximumWeightKilograms
        case .totalRepetitions: return totalRepetitions.map(Double.init)
        case .loggedVolume: return loggedVolumeKilograms
        case .estimatedOneRepMax: return estimatedOneRepMaxKilograms
        }
    }
}

public struct StrengthExerciseProgress: Identifiable, Equatable, Sendable {
    public let key: StrengthProgressKey
    public let name: String
    /// Chronological points, one per completed workout.
    public let points: [StrengthProgressPoint]
    public var id: StrengthProgressKey { key }

    public func bestPoint(for metric: StrengthProgressMetric) -> StrengthProgressPoint? {
        // Retain the first achieved record on an exact tie.
        var best: StrengthProgressPoint?
        for point in points {
            guard let value = point.value(for: metric) else { continue }
            if let previous = best?.value(for: metric), value <= previous { continue }
            best = point
        }
        return best
    }
}

public struct StrengthMuscleWeek: Identifiable, Equatable, Sendable {
    public let startDate: Date
    public let endDate: Date
    public let totalWorkingSets: Int
    public let unclassifiedWorkingSets: Int
    public let primarySets: [StrengthMuscle: Int]
    public let secondarySets: [StrengthMuscle: Int]
    public var id: Date { startDate }
}

public struct StrengthTrainingAnalyticsResult: Equatable, Sendable {
    public let exercises: [StrengthExerciseProgress]
    /// Chronological calendar weeks, including the current partial week.
    public let weeks: [StrengthMuscleWeek]
}

public enum StrengthTrainingAnalytics {
    public static func evaluate(
        sessions: [StoredWorkoutSession],
        catalog: [StrengthExerciseDefinition],
        asOf: Date = Date(),
        calendar: Calendar = .current,
        weekCount: Int = 8
    ) -> StrengthTrainingAnalyticsResult {
        let definitions = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Use the most recent version of each session. An in-progress or invalid
        // newer version must not be replaced with an older completed snapshot.
        var newest: [UUID: StoredWorkoutSession] = [:]
        for stored in sessions {
            let id = stored.session.id
            if let existing = newest[id], existing.updatedAt >= stored.updatedAt { continue }
            newest[id] = stored
        }
        let ordered = newest.values.filter { stored in
            guard stored.persistenceState == .completed,
                  let end = stored.session.timing.endDate else { return false }
            return stored.session.timing.startDate <= end && end <= asOf
        }.sorted {
            let lhs = $0.session.timing.startDate
            let rhs = $1.session.timing.startDate
            if lhs == rhs { return $0.session.id.uuidString < $1.session.id.uuidString }
            return lhs < rhs
        }

        var weeks: [Date: WeekAccumulator] = [:]
        if let current = calendar.dateInterval(of: .weekOfYear, for: asOf) {
            for offset in 0..<max(1, min(weekCount, 52)) {
                guard let date = calendar.date(byAdding: .weekOfYear, value: -offset, to: current.start),
                      let interval = calendar.dateInterval(of: .weekOfYear, for: date) else { continue }
                weeks[interval.start] = WeekAccumulator(interval: interval)
            }
        }

        var history: [StrengthProgressKey: ExerciseAccumulator] = [:]
        for stored in ordered {
            let session = stored.session
            let weekStart = calendar.dateInterval(of: .weekOfYear, for: session.timing.startDate)?.start
            var grouped: [StrengthProgressKey: SessionExercise] = [:]
            var seenSetIDs = Set<UUID>()

            for record in session.exerciseRecords where record.kind == .strength {
                let sets = record.strengthSets.filter { set in
                    set.isCompleted && !set.isWarmup && seenSetIDs.insert(set.id).inserted
                }
                guard !sets.isEmpty else { continue }
                let definition = record.exerciseID.flatMap { definitions[$0] }
                if let weekStart, var week = weeks[weekStart] {
                    week.total += sets.count
                    if let definition, let equipment = record.strengthEquipment,
                       definition.supportedEquipment.contains(equipment),
                       let targets = definition.muscleTargets {
                        for muscle in targets.primary { week.primary[muscle, default: 0] += sets.count }
                        for muscle in targets.secondary { week.secondary[muscle, default: 0] += sets.count }
                    } else {
                        week.unclassified += sets.count
                    }
                    weeks[weekStart] = week
                }

                guard let exerciseID = record.exerciseID,
                      !exerciseID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let equipment = record.strengthEquipment else { continue }
                let key = StrengthProgressKey(exerciseID: exerciseID, equipment: equipment)
                let recordName = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = definition?.name ?? (recordName.isEmpty ? exerciseID : recordName)
                if var existing = grouped[key] {
                    existing.sets.append(contentsOf: sets)
                    grouped[key] = existing
                } else {
                    grouped[key] = SessionExercise(name: name, sets: sets)
                }
            }

            for (key, exercise) in grouped {
                let point = makePoint(session: session, key: key, sets: exercise.sets)
                if var previous = history[key] {
                    previous.name = exercise.name
                    previous.points.append(point)
                    history[key] = previous
                } else {
                    history[key] = ExerciseAccumulator(name: exercise.name, points: [point])
                }
            }
        }

        let exercises = history.map { key, value in
            StrengthExerciseProgress(key: key, name: value.name, points: value.points)
        }.sorted {
            if $0.name != $1.name { return $0.name < $1.name }
            if $0.key.exerciseID != $1.key.exerciseID { return $0.key.exerciseID < $1.key.exerciseID }
            return $0.key.equipment.rawValue < $1.key.equipment.rawValue
        }
        return StrengthTrainingAnalyticsResult(
            exercises: exercises,
            weeks: weeks.values.sorted { $0.interval.start < $1.interval.start }.map {
                StrengthMuscleWeek(startDate: $0.interval.start, endDate: $0.interval.end,
                                   totalWorkingSets: $0.total, unclassifiedWorkingSets: $0.unclassified,
                                   primarySets: $0.primary, secondarySets: $0.secondary)
            }
        )
    }

    private static func makePoint(session: WorkoutSession, key: StrengthProgressKey,
                                  sets: [StrengthSetRecord]) -> StrengthProgressPoint {
        let usesExternalLoad: Bool
        switch key.equipment {
        case .barbell, .dumbbell, .machine, .kettlebell, .cable: usesExternalLoad = true
        case .bodyweight, .resistanceBand, .other: usesExternalLoad = false
        }

        let repetitions = sets.compactMap { validRepetitions($0.repetitions) }
        let weights = sets.compactMap { set -> Double? in
            guard usesExternalLoad, let weight = set.weightKilograms, weight.isFinite, weight > 0 else { return nil }
            return weight
        }
        let volumes = sets.compactMap { set -> Double? in
            guard usesExternalLoad, let weight = set.weightKilograms, weight.isFinite, weight > 0,
                  let reps = validRepetitions(set.repetitions) else { return nil }
            let volume = weight * Double(reps)
            return volume.isFinite ? volume : nil
        }
        let volumeSum = volumes.reduce(0, +)
        let estimates = sets.compactMap { set -> Double? in
            guard usesExternalLoad, let weight = set.weightKilograms,
                  let reps = validRepetitions(set.repetitions) else { return nil }
            return estimatedOneRepMax(weightKilograms: weight, repetitions: reps)
        }
        return StrengthProgressPoint(
            id: session.id, date: session.timing.startDate, workingSets: sets.count,
            totalRepetitions: repetitions.isEmpty ? nil : repetitions.reduce(0, +),
            maximumWeightKilograms: weights.max(),
            loggedVolumeKilograms: volumes.isEmpty || !volumeSum.isFinite ? nil : volumeSum,
            volumeSetCount: volumes.count, estimatedOneRepMaxKilograms: estimates.max()
        )
    }

    private static func validRepetitions(_ value: Int?) -> Int? {
        guard let value, (1...999).contains(value) else { return nil }
        return value
    }

    /// A conservative Epley estimate for historical low-repetition sets.
    /// A recorded single is its recorded load, not an inflated formula output.
    /// This is not a tested maximum or a prescribed next-session weight.
    public static func estimatedOneRepMax(weightKilograms: Double, repetitions: Int) -> Double? {
        guard weightKilograms.isFinite, weightKilograms > 0, (1...10).contains(repetitions) else { return nil }
        if repetitions == 1 { return weightKilograms }
        let estimate = weightKilograms * (1 + Double(repetitions) / 30)
        return estimate.isFinite ? estimate : nil
    }

    private struct SessionExercise {
        let name: String
        var sets: [StrengthSetRecord]
    }

    private struct ExerciseAccumulator {
        var name: String
        var points: [StrengthProgressPoint]
    }

    private struct WeekAccumulator {
        let interval: DateInterval
        var total = 0
        var unclassified = 0
        var primary: [StrengthMuscle: Int] = [:]
        var secondary: [StrengthMuscle: Int] = [:]
    }
}
