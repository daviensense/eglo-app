import Foundation

struct AutomationStage: Codable, Identifiable, Equatable {
    var id: UUID
    var minuteOfDay: Int
    var brightness: Int
    var temperature: Int
    var transitionMinutes: Int
}

struct AutomationPlan: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var isEnabled: Bool
    var targetIDs: [String]
    var stages: [AutomationStage]

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LibraryError.invalidResponse("Plán musí mít název.")
        }
        guard !targetIDs.isEmpty, !stages.isEmpty else {
            throw LibraryError.invalidResponse("Plán musí mít alespoň jedno světlo nebo skupinu a jednu fázi.")
        }
        for stage in stages {
            guard (0..<1440).contains(stage.minuteOfDay), (1...100).contains(stage.brightness),
                  (0...100).contains(stage.temperature), (0...180).contains(stage.transitionMinutes) else {
                throw LibraryError.invalidResponse("Fáze plánu obsahuje neplatný čas, jas, teplotu nebo délku přechodu.")
            }
        }
        guard Set(stages.map(\.minuteOfDay)).count == stages.count else {
            throw LibraryError.invalidResponse("Dvě fáze plánu nemohou začínat ve stejný čas.")
        }
    }
}

enum AutomationTarget {
    static func light(_ id: String) -> String { "light:\(id)" }
    static func group(_ id: UUID) -> String { "group:\(id.uuidString)" }
}

extension LightLibrary {
    func lightIDs(forTargets targets: [String]) -> [String] {
        var result: [String] = []
        for target in targets {
            var ids: [String] = []
            if target.hasPrefix("light:") {
                ids = [String(target.dropFirst(6))]
            } else if target.hasPrefix("group:"), let uuid = UUID(uuidString: String(target.dropFirst(6))),
                      let group = groups.first(where: { $0.id == uuid }) {
                ids = group.lightIDs
            }
            for id in ids where !result.contains(id) && lights.contains(where: { $0.id == id }) {
                result.append(id)
            }
        }
        return result
    }
}

struct ActiveStage: Equatable {
    let stage: AutomationStage
    let start: Date

    var key: String {
        "\(stage.id.uuidString)|\(Int(start.timeIntervalSince1970))|\(stage.brightness)|\(stage.temperature)|\(stage.transitionMinutes)"
    }
}

struct RampState: Codable, Equatable {
    var stageKey: String
    var startedAt: Date
    var fromBrightness: Int
    var fromTemperature: Int
    var finished: Bool
}

enum AutomationEngine {
    static let retryInterval: TimeInterval = 60
    static let reachabilityInterval: TimeInterval = 15 * 60

    static func nextRefresh(at now: Date, nextStage: Date?, hasUnfinishedRamp: Bool) -> Date {
        let nextCheck = now.addingTimeInterval(hasUnfinishedRamp ? retryInterval : reachabilityInterval)
        return min(nextStage ?? nextCheck, nextCheck)
    }

    static func stageTime(_ stage: AutomationStage) -> DateComponents {
        DateComponents(hour: stage.minuteOfDay / 60, minute: stage.minuteOfDay % 60, second: 0)
    }

    static func activeStage(of plan: AutomationPlan, at now: Date, calendar: Calendar = .current) -> ActiveStage? {
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return nil }
        return [today, yesterday].lazy.compactMap { day in
            plan.stages.compactMap { stage -> ActiveStage? in
                guard let start = calendar.nextDate(after: day.addingTimeInterval(-1), matching: stageTime(stage),
                                                    matchingPolicy: .nextTime),
                      calendar.isDate(start, inSameDayAs: day), start <= now else { return nil }
                return ActiveStage(stage: stage, start: start)
            }.max { $0.start < $1.start }
        }.first
    }

    static func progress(startedAt: Date, minutes: Int, now: Date) -> Double {
        guard minutes > 0 else { return 1 }
        return min(1, max(0, now.timeIntervalSince(startedAt) / Double(minutes * 60)))
    }

    static func interpolate(from: Int, to: Int, progress: Double) -> Int {
        Int((Double(from) + Double(to - from) * progress).rounded())
    }
}
