import Combine
import Foundation

/// A reusable local skill saved from a succeeded AI workflow or Mini-DSL script.
///
/// Always uses a hand-written backwards-compatible `init(from:)` with `decodeIfPresent`
/// defaults so future schema additions never break persisted `skills.json` files.
struct SavedSkill: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var triggerPhrases: [String]
    var summary: String
    var dslScript: String
    let createdAt: Date
    var lastRunAt: Date?
    var runCount: Int
    var isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case triggerPhrases
        case summary
        case dslScript
        case createdAt
        case lastRunAt
        case runCount
        case isEnabled
    }

    init(
        id: UUID = UUID(),
        name: String,
        triggerPhrases: [String],
        summary: String = "",
        dslScript: String,
        createdAt: Date = Date(),
        lastRunAt: Date? = nil,
        runCount: Int = 0,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.triggerPhrases = triggerPhrases
        self.summary = summary
        self.dslScript = dslScript
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
        self.runCount = runCount
        self.isEnabled = isEnabled
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "未命名技能"
        let decodedTriggers = try container.decodeIfPresent([String].self, forKey: .triggerPhrases) ?? []
        triggerPhrases = decodedTriggers.isEmpty ? [name] : decodedTriggers
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        dslScript = try container.decodeIfPresent(String.self, forKey: .dslScript) ?? ""
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastRunAt = try container.decodeIfPresent(Date.self, forKey: .lastRunAt)
        runCount = try container.decodeIfPresent(Int.self, forKey: .runCount) ?? 0
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

/// Persists saved local skills as JSON under `Application Support/SiriAuto/skills.json`
/// and matches spoken/typed user utterances against enabled skill trigger phrases.
@MainActor
final class SkillStore: ObservableObject {
    static let shared = SkillStore()

    @Published private(set) var skills: [SavedSkill] = []

    private let fileURL: URL

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        load()
    }

    /// Saves a new skill or updates an existing skill with the same normalized name.
    @discardableResult
    func save(
        name: String,
        triggerPhrases: [String],
        summary: String = "",
        dslScript: String
    ) -> SavedSkill {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = cleanName.isEmpty ? "快捷技能" : cleanName
        var cleanedTriggers: [String] = []
        for phrase in triggerPhrases {
            let trimmed = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !cleanedTriggers.contains(trimmed) {
                cleanedTriggers.append(trimmed)
            }
        }
        if cleanedTriggers.isEmpty {
            cleanedTriggers = [resolvedName]
        }
        let cleanSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanScript = dslScript.trimmingCharacters(in: .whitespacesAndNewlines)

        let normalizedTarget = Self.normalize(resolvedName)
        if let index = skills.firstIndex(where: { Self.normalize($0.name) == normalizedTarget }) {
            var updated = skills[index]
            updated.name = resolvedName
            updated.triggerPhrases = cleanedTriggers
            if !cleanSummary.isEmpty { updated.summary = cleanSummary }
            updated.dslScript = cleanScript
            skills[index] = updated
            persist()
            return updated
        }

        let created = SavedSkill(
            name: resolvedName,
            triggerPhrases: cleanedTriggers,
            summary: cleanSummary,
            dslScript: cleanScript
        )
        skills.insert(created, at: 0)
        persist()
        return created
    }

    func setEnabled(_ id: UUID, isEnabled: Bool) {
        guard let index = skills.firstIndex(where: { $0.id == id }) else { return }
        guard skills[index].isEnabled != isEnabled else { return }
        skills[index].isEnabled = isEnabled
        persist()
    }

    func delete(_ id: UUID) {
        let before = skills.count
        skills.removeAll { $0.id == id }
        if skills.count != before {
            persist()
        }
    }

    func delete(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where skills.indices.contains(index) {
            skills.remove(at: index)
        }
        persist()
    }

    func recordRun(_ id: UUID, at date: Date = Date()) {
        guard let index = skills.firstIndex(where: { $0.id == id }) else { return }
        skills[index].runCount += 1
        skills[index].lastRunAt = date
        persist()
    }

    func skill(id: UUID) -> SavedSkill? {
        skills.first { $0.id == id }
    }

    /// Matches an utterance against all enabled skills using high-confidence Chinese/English
    /// trigger matching so unrelated instructions are never accidentally hijacked.
    func match(utterance: String) -> SavedSkill? {
        Self.match(utterance: utterance, in: skills)
    }

    nonisolated static func match(utterance: String, in skills: [SavedSkill]) -> SavedSkill? {
        let normalizedUtterance = stripPoliteWrappers(normalize(utterance))
        guard !normalizedUtterance.isEmpty else { return nil }

        var bestSkill: SavedSkill?
        var bestScore = 0

        for skill in skills where skill.isEnabled && !skill.dslScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let candidates = skill.triggerPhrases.isEmpty ? [skill.name] : skill.triggerPhrases
            for rawTrigger in candidates {
                let trigger = stripPoliteWrappers(normalize(rawTrigger))
                guard !trigger.isEmpty else { continue }
                let score = matchScore(utterance: normalizedUtterance, trigger: trigger)
                if score > bestScore {
                    bestScore = score
                    bestSkill = skill
                }
            }
        }

        return bestSkill
    }

    private nonisolated static func matchScore(utterance: String, trigger: String) -> Int {
        if utterance == trigger {
            return 1000 + trigger.count
        }
        // High-confidence prefix/suffix match for slight voice recognition padding
        // (e.g. "帮我每天签到一下" matching trigger "每天签到"), only when trigger covers >= 75%
        // of the stripped utterance and is at least 3 characters long.
        if trigger.count >= 3,
           utterance.hasPrefix(trigger) || utterance.hasSuffix(trigger),
           Double(trigger.count) / Double(max(1, utterance.count)) >= 0.75 {
            return 500 + trigger.count
        }
        return 0
    }

    nonisolated static func normalize(_ raw: String) -> String {
        let trimmed = raw
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let punctuation = CharacterSet(charactersIn: ".,!?;:'\"()[]{}，。！？；：、（）【】「」『』“”‘’~·… ")
        let collapsed = trimmed
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.trimmingCharacters(in: punctuation)
    }

    private nonisolated static func stripPoliteWrappers(_ text: String) -> String {
        var result = text
        let prefixes = [
            "请帮我", "麻烦帮我", "帮我执行技能", "帮我运行技能", "帮我执行", "帮我运行",
            "执行技能", "运行技能", "启动技能", "打开技能", "帮我", "麻烦", "请",
            "please run skill ", "please execute ", "run skill ", "execute skill ", "please ",
        ]
        var changed = true
        while changed {
            changed = false
            for prefix in prefixes where result.hasPrefix(prefix) {
                let remainder = String(result.dropFirst(prefix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !remainder.isEmpty {
                    result = remainder
                    changed = true
                    break
                }
            }
        }
        let suffixes = ["一下子", "一下吧", "一下", "吧", "呗", " please"]
        for suffix in suffixes where result.hasSuffix(suffix) {
            let remainder = String(result.dropLast(suffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !remainder.isEmpty {
                result = remainder
                break
            }
        }
        return result
    }

    // MARK: - Persistence

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            skills = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([SavedSkill].self, from: data) {
            skills = decoded
        } else {
            skills = []
        }
    }

    private func persist() {
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(skills) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    private static func defaultFileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("SiriAuto", isDirectory: true)
            .appendingPathComponent("skills.json", isDirectory: false)
    }
}
