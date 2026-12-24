import Foundation
import Testing
import WakTrainerCoreModels
import WakTrainerDomainWorkout

@Suite("Strength exercise muscle metadata")
struct StrengthMuscleTargetsTests {
    @Test("Legacy definitions retain their existing JSON and default to unknown targets")
    func legacyDefinition() throws {
        let data = Data(#"{"id":"bench_press","name":"Bench Press","supportedEquipment":["barbell"]}"#.utf8)
        let exercise = try JSONDecoder().decode(StrengthExerciseDefinition.self, from: data)
        #expect(exercise.muscleTargets == nil)
        #expect(exercise.supportedEquipment == [.barbell])
        let object = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(exercise)
        ) as? [String: Any])
        #expect(object["muscleTargets"] == nil)
    }

    @Test("Primary and secondary muscle groups round-trip with an exercise")
    func roundTrip() throws {
        let targets = try #require(StrengthMuscleTargets(
            primary: [.chest], secondary: [.triceps, .anteriorDeltoids]
        ))
        let exercise = StrengthExerciseDefinition(
            id: "bench_press", name: "Bench Press", supportedEquipment: [.barbell],
            muscleTargets: targets
        )
        let decoded = try JSONDecoder().decode(
            StrengthExerciseDefinition.self, from: JSONEncoder().encode(exercise)
        )
        #expect(decoded == exercise)
        #expect(decoded.muscleTargets?.primary == [.chest])
        #expect(decoded.muscleTargets?.secondary == [.triceps, .anteriorDeltoids])
    }

    @Test("Empty, duplicate, and overlapping groups are invalid")
    func validation() {
        #expect(StrengthMuscleTargets(primary: []) == nil)
        #expect(StrengthMuscleTargets(primary: [.chest, .chest]) == nil)
        #expect(StrengthMuscleTargets(primary: [.chest], secondary: [.chest]) == nil)
        #expect(StrengthMuscleTargets(primary: [.chest], secondary: [.triceps, .triceps]) == nil)
        #expect(StrengthMuscleTargets(primary: [.chest]) != nil)
    }

    @Test("Invalid stored classifications fail decoding")
    func decodingValidation() {
        for json in [
            #"{"primary":[],"secondary":["chest"]}"#,
            #"{"primary":["chest"],"secondary":["chest"]}"#,
            #"{"primary":["unrecognized"]}"#
        ] {
            #expect(throws: DecodingError.self) {
                _ = try JSONDecoder().decode(StrengthMuscleTargets.self, from: Data(json.utf8))
            }
        }
    }
}
