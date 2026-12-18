import XCTest
import ActionModels
@testable import Stardive

final class ActionCatalogTests: XCTestCase {
    func testCatalogKeepsOnlyVisionChatModelsAndDeduplicates() throws {
        let data = Data(#"""
        {"data":[
          {"id":"acme/sight","name":"Acme: Sight","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"pricing":{"prompt":"0.000000034","completion":"0.000005"}},
          {"id":"acme/sight","architecture":{"input_modalities":["text","image"],"output_modalities":["text"]}},
          {"id":"acme/text","architecture":{"input_modalities":["text"],"output_modalities":["text"]}},
          {"id":"acme/bad","architecture":{"input_modalities":["image","text"],"output_modalities":["image"]}},
          {"id":"acme/sight:batch","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]}},
          {"id":"acme/nochat","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"endpoints":["/api/v1/responses"]},
          {"id":"missing-fields"},
          {"id":"other/vision","name":"Partner: View","architecture":{"input_modalities":["image","text"],"output_modalities":["text"]},"pricing":{"prompt":"0","completion":"-1"}}
        ]}
        """#.utf8)
        let models = try CatalogModel.decode(data)
        XCTAssertEqual(models.map(\.id), ["acme/sight", "other/vision"])
        XCTAssertTrue(models[0].matches("ACME"))
        XCTAssertTrue(models[0].matches("sight"))
        XCTAssertTrue(models[1].matches("other"))
        XCTAssertTrue(models[1].matches("partner"))
        XCTAssertFalse(models[1].matches("acme"))
        XCTAssertEqual(models[0].inputPrice, "$0.034")
        XCTAssertEqual(models[0].outputPrice, "$5")
        XCTAssertEqual(models[1].inputPrice, "$0")
        XCTAssertEqual(models[1].outputPrice, "Varies")
    }

    func testLegacyChoicesAndNewSlugs() {
        for (stored, preset) in [("deepSeek", ActionPreset.deepSeek), ("gemini", .gemini), ("opus", .opus), ("terra", .terra)] {
            XCTAssertEqual(ActionChoice(rawValue: stored), .model(preset.rawValue))
        }
        XCTAssertEqual(ActionChoice(rawValue: "acme/vision"), .model("acme/vision"))
        XCTAssertEqual(ActionChoice(rawValue: "automatic"), .automatic)
        XCTAssertNil(ActionChoice(rawValue: ""))
    }
}
