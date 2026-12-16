import XCTest
@testable import VoiceCore

final class SentenceChunkerTests: XCTestCase {
    /// Feeds the text in pieces of 1 to 4 characters, as a token stream would, and returns everything spoken.
    private func spoken(_ text: String) -> [String] {
        var chunker = SentenceChunker()
        var out: [String] = []
        var i = text.startIndex
        var k = 0
        while i < text.endIndex {
            let j = text.index(i, offsetBy: [3, 1, 4, 2][k % 4], limitedBy: text.endIndex) ?? text.endIndex
            out += chunker.push(String(text[i..<j]))
            i = j
            k += 1
        }
        if let rest = chunker.flush() { out.append(rest) }
        return out
    }

    func testFirstPieceEndsAfterSixWordsWithoutPunctuation() {
        XCTAssertEqual(spoken("The sky appears blue because of a thing called Rayleigh scattering. It is light."),
                       ["The sky appears blue because of", "a thing called Rayleigh scattering.", "It is light."])
    }

    func testAnEarlyCommaStillWins() {
        XCTAssertEqual(spoken("Well then my friend, the sky is blue. Yes."), ["Well then my friend,", "the sky is blue.", "Yes."])
    }

    func testAShortFirstSentenceIsNotCut() {
        XCTAssertEqual(spoken("Hello there. How are you today my good old friend of mine?"),
                       ["Hello there.", "How are you today my good old friend of mine?"])
    }

    func testOnlyTheFirstPieceIsCutByWords() {
        XCTAssertEqual(spoken("One two three four five six seven eight nine ten. Next sentence has many words in it too okay."),
                       ["One two three four five six", "seven eight nine ten.", "Next sentence has many words in it too okay."])
    }

    func testMarkdownIsStrippedFromAnEarlyPiece() {
        XCTAssertEqual(spoken("**Navigation and communication gear comes first** in every pack. Done."),
                       ["Navigation and communication gear comes first", "in every pack.", "Done."])
    }

    func testNumbersAreNotCountedAsWords() {
        XCTAssertEqual(spoken("It is 3.5 metres long and very heavy indeed. Ok."), ["It is 3.5 metres long and very", "heavy indeed.", "Ok."])
    }

    func testFewerThanSixWordsWaitForTheEnd() {
        XCTAssertEqual(spoken("Just five words right here"), ["Just five words right here"])
    }

    func testOtherLanguages() {
        XCTAssertEqual(spoken("Taivas näyttää siniseltä koska valo siroaa ilmakehässä voimakkaasti. Niin."),
                       ["Taivas näyttää siniseltä koska valo siroaa", "ilmakehässä voimakkaasti.", "Niin."])
    }

    func testResetArmsTheFirstPieceAgain() {
        var chunker = SentenceChunker()
        _ = chunker.push("a b c d e f g ")
        chunker.reset()
        XCTAssertEqual(chunker.push("One two three four five six seven "), ["One two three four five six"])
    }
}

final class SentenceChunkerCodeTests: XCTestCase {
    /// Code blocks aren't read out; the words around them are.
    func testCodeBlockSkipped() {
        var c = SentenceChunker()
        let text = "Here is how to do it.\n```python\nimport xml.etree.ElementTree as ET\nroot = ET.parse('a.xml').getroot()\n```\nThat reads the file. Then print it.\n"
        var said: [String] = []
        var i = text.startIndex
        while i < text.endIndex {
            let j = text.index(i, offsetBy: 3, limitedBy: text.endIndex) ?? text.endIndex
            said += c.push(String(text[i..<j]))
            i = j
        }
        if let rest = c.flush() { said.append(rest) }
        let all = said.joined(separator: " ")
        XCTAssertFalse(all.contains("import"), all)
        XCTAssertFalse(all.contains("parse"), all)
        XCTAssertTrue(all.contains("Here is how to do it"), all)
        XCTAssertTrue(all.contains("That reads the file"), all)
        XCTAssertTrue(all.contains("Then print it"), all)
    }
}
