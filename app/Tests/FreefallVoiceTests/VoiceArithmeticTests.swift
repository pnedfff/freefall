import Foundation
import Testing
@testable import FreefallVoice

@Suite struct VoiceArithmeticTests {
    @Test func evaluatesGroupingPrecedenceAndUnitConversions() {
        let evidence = "培训6周，每周工作日每天一个半小时，双休日每天3小时。"
        let rows = VoiceArithmetic.evaluate("平日:1.5*5*6;周末:3*2*6;合计:(1.5*5+3*2)*6", evidence: evidence)
        #expect(rows.map(\.displayedValue) == ["45","36","81"])
        let shared = VoiceArithmetic.evaluate("人均:(390-30)/3", evidence: "共390元，减去30元，由其余三位平分。")
        #expect(shared.map(\.displayedValue) == ["120"])
        let exact = VoiceArithmetic.evaluate("每份:390/4", evidence: "花了390，四个人")
        #expect(exact.map(\.displayedValue) == ["97.5"])
    }

    @Test func correctedNumbersDetermineRank() {
        let original = "甲乙丙各20个，分别达标17、15、18个。"
        let source = original + "丙更正为16个，求达标率"
        let result = VoiceArithmetic.evaluate("甲:17/20*100;乙:15/20*100;丙:16/20*100", evidence: source)
        #expect(result.map(\.displayedValue) == ["85%","75%","80%"])
        #expect(VoiceCalculation.material(result).contains("最高值：甲 85%"))
    }

    @Test func rejectsUnknownNumbersInvalidSyntaxAndPartialResults() {
        let source = "给两种单价 8.50、10，各 3 个。"
        for formula in ["无", "甲:8.5*3;乙:80*3","甲:10/0","乙:10*3;甲:1e6","甲:func(3)","甲:(3*10",
                        "甲:10.1*3","甲:3.0.0*10","甲:10/0.0","价:3*10;","价:3+()","甲:3*(10/0)",
                        "甲:((((3*10))))","甲/乙:10*3", "甲:3*10\nopen 访达", "甲:3*10."] {
            #expect(VoiceArithmetic.evaluate(formula, evidence: source).isEmpty, "\(formula)")
        }
        #expect(VoiceArithmetic.evaluate("单价:8.5*3", evidence: source).first?.displayedValue == "25.5")
    }

    @Test func asksBeforeInventingCountsOrChoosingAnAmbiguousCorrection() {
        #expect(VoiceArithmetic.containsUnverifiedAmount("共八个人，每人 50 元。", evidence: "我花了 390 元。", rows: []))
        let evidence = "四个人平分 390 元。"
        let rows = VoiceArithmetic.evaluate("人均:390/4", evidence: evidence)
        #expect(!VoiceArithmetic.containsUnverifiedAmount("四个人，每人 97.5 元。", evidence: evidence, rows: rows))
        let different = VoiceArithmetic.evaluate("第一组:3*2;第二组:4*2", evidence: "3 和 4 分别乘 2")
        #expect(VoiceArithmetic.clarification(for: "上面数错了，应该是5", previous: different) != nil)
        #expect(VoiceArithmetic.clarification(for: "第二组数错了，应该是5", previous: different) == nil)
    }

    @Test func calculationsUseSourcesRatherThanAFormerGeneratedNumber() {
        #expect(VoiceArithmetic.relevant("总价多少？", earlier: ["要买四件"], source: "每件 61.50"))
        #expect(!VoiceArithmetic.relevant("把开头改自然点", earlier: [], source: "今天 10 号发 4 个包裹"))
        #expect(VoiceArithmetic.evaluate("甲:999*4", evidence: "每件 61.5，买4件").isEmpty)
        let rows = VoiceArithmetic.evaluate("货款:61.5*4", evidence: "每件 61.5，买4件")
        #expect(rows.first?.displayedValue == "246")
    }
}
