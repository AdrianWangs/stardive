import Foundation
import XCTest
@testable import Stardive

final class SkillStoreTests: XCTestCase {
    func testSavedSkillBackwardsCompatibleDecodingWithMissingFields() throws {
        // Simulates an older or minimal persisted record missing optional/newly added keys.
        let minimalJSON = """
        {
          "name": "每日签到",
          "dslScript": "open \\"美团\\"\\ntap_text \\"签到\\""
        }
        """
        let decoded = try JSONDecoder().decode(SavedSkill.self, from: Data(minimalJSON.utf8))
        XCTAssertEqual(decoded.name, "每日签到")
        XCTAssertEqual(decoded.triggerPhrases, ["每日签到"])
        XCTAssertEqual(decoded.summary, "")
        XCTAssertEqual(decoded.dslScript, "open \"美团\"\ntap_text \"签到\"")
        XCTAssertEqual(decoded.runCount, 0)
        XCTAssertNil(decoded.lastRunAt)
        XCTAssertTrue(decoded.isEnabled)
    }

    @MainActor
    func testSkillStoreSaveEnableDeleteAndReloadPersistence() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("stardive-skill-tests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = tempDir.appendingPathComponent("skills.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SkillStore(fileURL: fileURL)
        XCTAssertTrue(store.skills.isEmpty)

        let saved = store.save(
            name: "点常喝瑞幸",
            triggerPhrases: ["点常喝瑞幸", "来杯生椰拿铁"],
            summary: "打开瑞幸并加购生椰拿铁",
            dslScript: "open \"瑞幸咖啡\"\ntap_text \"生椰拿铁\""
        )
        XCTAssertEqual(store.skills.count, 1)
        XCTAssertEqual(saved.runCount, 0)
        XCTAssertTrue(saved.isEnabled)

        store.recordRun(saved.id)
        store.setEnabled(saved.id, isEnabled: false)

        // Reload from disk in a fresh store instance.
        let reloaded = SkillStore(fileURL: fileURL)
        XCTAssertEqual(reloaded.skills.count, 1)
        XCTAssertEqual(reloaded.skills[0].id, saved.id)
        XCTAssertEqual(reloaded.skills[0].runCount, 1)
        XCTAssertNotNil(reloaded.skills[0].lastRunAt)
        XCTAssertFalse(reloaded.skills[0].isEnabled)
        XCTAssertNil(reloaded.match(utterance: "来杯生椰拿铁"), "Disabled skill must not match")

        reloaded.setEnabled(saved.id, isEnabled: true)
        XCTAssertEqual(reloaded.match(utterance: "请帮我来杯生椰拿铁一下")?.id, saved.id)

        reloaded.delete(saved.id)
        XCTAssertTrue(reloaded.skills.isEmpty)
        let afterDelete = SkillStore(fileURL: fileURL)
        XCTAssertTrue(afterDelete.skills.isEmpty)
    }

    func testTriggerMatchingSupportsChineseEnglishAndPolitePrefixesWithoutFalsePositives() {
        let skills = [
            SavedSkill(
                name: "每日签到",
                triggerPhrases: ["每日签到", "daily checkin"],
                dslScript: "open \"App\"\ntap_text \"签到\"",
                isEnabled: true
            ),
            SavedSkill(
                name: "停用技能",
                triggerPhrases: ["清空购物车"],
                dslScript: "tap_text \"清空\"",
                isEnabled: false
            ),
        ]

        XCTAssertEqual(SkillStore.match(utterance: "每日签到", in: skills)?.name, "每日签到")
        XCTAssertEqual(SkillStore.match(utterance: "帮我每日签到一下！", in: skills)?.name, "每日签到")
        XCTAssertEqual(SkillStore.match(utterance: "Please run skill Daily Checkin.", in: skills)?.name, "每日签到")
        // Disabled skill must not trigger.
        XCTAssertNil(SkillStore.match(utterance: "清空购物车", in: skills))
        // Unrelated longer sentence mentioning a keyword must not falsely hijack the request.
        XCTAssertNil(SkillStore.match(utterance: "帮我看看昨天每日签到是不是漏掉积分了", in: skills))
    }
}
