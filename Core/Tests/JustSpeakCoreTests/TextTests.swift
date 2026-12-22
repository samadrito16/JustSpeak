import Foundation
import Testing
@testable import JustSpeakCore

@Suite("Text rules")
struct TextRulesTests {
    // MARK: Spoken line breaks

    @Test func expandsSpokenLineBreaks() {
        #expect(TextRules.expandSpokenLineBreaks("First line new line second line") == "First line \n second line")
        #expect(TextRules.expandSpokenLineBreaks("First line New Line second line") == "First line \n second line")
        #expect(TextRules.expandSpokenLineBreaks("One new paragraph Two") == "One \n\n Two")
        #expect(TextRules.expandSpokenLineBreaks("a newline b") == "a \n b")
        #expect(TextRules.expandSpokenLineBreaks("") == "")
        #expect(TextRules.expandSpokenLineBreaks("renew line") == "renew line")
        #expect(TextRules.expandSpokenLineBreaks("new lines") == "new lines")
    }

    // MARK: Fillers

    @Test func removesHesitationFillers() {
        #expect(TextRules.removeFillers("Um, I think um we should go, uh, now.") == "I think we should go, now.")
        #expect(TextRules.removeFillers("This is hmm good") == "This is good")
        #expect(TextRules.removeFillers("hmm") == "")
        #expect(TextRules.removeFillers("So, um, we can start.") == "So, we can start.")
        #expect(TextRules.removeFillers("Uhh I mean erm yes") == "I mean yes")
        #expect(TextRules.removeFillers("hmm okay") == "okay")
        #expect(TextRules.removeFillers("okay hmm") == "okay")
    }

    @Test func fillersDoNotEatOrdinaryWords() {
        #expect(TextRules.removeFillers("An umbrella and a humming drum") == "An umbrella and a humming drum")
        #expect(TextRules.removeFillers("human, humble, umami") == "human, humble, umami")
        #expect(TextRules.removeFillers("uh-huh") == "uh-huh")
    }

    // MARK: Dictionary

    @Test func dictionaryAppliesLongestFirstCaseInsensitively() {
        let entries = [
            DictionaryEntry(source: "open ai", replacement: "OpenAI"),
            DictionaryEntry(source: "open ai labs", replacement: "OpenAI Labs"),
            DictionaryEntry(source: "teh", replacement: "the", enabled: false),
        ]
        let result = TextRules.applyDictionary("Open AI Labs and open ai and teh.", entries: entries)
        #expect(result.text == "OpenAI Labs and OpenAI and teh.")
        #expect(result.dictionaryReplacements == 2)
    }

    @Test func dictionaryRespectsWordBoundariesAndSpecialCharacters() {
        let entries = [
            DictionaryEntry(source: "c++", replacement: "C++"),
            DictionaryEntry(source: "ananya", replacement: "Ananya"),
        ]
        let result = TextRules.applyDictionary("I use c++ with Ananya; ananyaa stays.", entries: entries)
        #expect(result.text == "I use C++ with Ananya; ananyaa stays.")
        #expect(result.dictionaryReplacements == 2)
    }

    @Test func dictionaryHandlesIndicSources() {
        let entries = [DictionaryEntry(source: "अनन्या", replacement: "Ananya")]
        let result = TextRules.applyDictionary("मेरा नाम अनन्या है", entries: entries)
        #expect(result.text == "मेरा नाम Ananya है")
        #expect(result.dictionaryReplacements == 1)
    }

    @Test func splitWordsAreNotReplaced() {
        let entries = [DictionaryEntry(source: "ai", replacement: "AI")]
        let result = TextRules.applyDictionary("said email ai", entries: entries)
        #expect(result.text == "said email AI")
        #expect(result.dictionaryReplacements == 1)
    }

    // MARK: Whitespace

    @Test func tidiesWhitespaceWithoutDroppingWords() {
        #expect(TextRules.tidyWhitespace("  Hello   world  ,  again \n  next  ") == "Hello world, again\nnext")
        #expect(TextRules.tidyWhitespace("a\u{00A0}b") == "a b")
        #expect(TextRules.tidyWhitespace("one\n\n\n\ntwo") == "one\n\ntwo")
        #expect(TextRules.tidyWhitespace("check (this )") == "check (this)")
        #expect(TextRules.tidyWhitespace("  ") == "")
    }

    // MARK: Full pipeline

    @Test func applyAllRunsFillersDictionaryAndWhitespace() {
        let entries = [DictionaryEntry(source: "open ai", replacement: "OpenAI")]
        let result = TextRules.applyAll(
            "um please open ai new line thanks",
            outputScript: .native,
            dictionary: entries
        )
        #expect(result.text == "please OpenAI\nthanks")
        #expect(result.dictionaryReplacements == 1)
    }

    @Test func applyAllLATINIZESAndReappliesLatinDictionary() {
        let entries = [DictionaryEntry(source: "mera", replacement: "Mera")]
        let raw = "मेरा नाम अनन्या है"
        let native = TextRules.applyAll(raw, outputScript: .native, dictionary: entries)
        #expect(ScriptConverter.containsIndicScript(native.text))
        #expect(native.text == raw)
        #expect(native.dictionaryReplacements == 0)

        // The Latin dictionary entry can only match after the Devanagari has been romanized.
        let latin = TextRules.applyAll(raw, outputScript: .latin, dictionary: entries)
        #expect(!ScriptConverter.containsIndicScript(latin.text))
        #expect(latin.text.hasPrefix("Mera "))
        #expect(latin.dictionaryReplacements == 1)
    }

    @Test func nativeOutputKeepsIndicScript() {
        let result = TextRules.applyAll("नमस्ते दोस्त", outputScript: .native, dictionary: [])
        #expect(result.text == "नमस्ते दोस्त")
    }

    @Test func modeTextHandlingOverridesParagraphsFillersAndCapitalization() {
        let handling = ModeTextHandling(
            smartSpacing: .enabled,
            smartCapitalization: .enabled,
            smartParagraphs: .disabled,
            cleanupMode: .disabled
        )
        let result = TextRules.applyAll(
            "um hello new line world. next sentence",
            outputScript: .native,
            dictionary: [],
            handling: handling
        )
        // cleanupMode .disabled keeps "um", smartParagraphs .disabled keeps "new line",
        // smartCapitalization .enabled capitalizes sentence starts.
        #expect(result.text == "Um hello new line world. Next sentence")
    }
}

@Suite("Cleanup decider")
struct CleanupDeciderTests {
    @Test func skipsShortCleanSentences() {
        #expect(CleanupDecider.isShortAndClean("Hello there."))
        #expect(CleanupDecider.isShortAndClean("Please send the report to Rohan by Friday."))
        #expect(CleanupDecider.isShortAndClean("ठीक है।"))
    }

    @Test func doesNotSkipWhenCleanupIsNeeded() {
        #expect(!CleanupDecider.isShortAndClean("um hello there"))
        #expect(!CleanupDecider.isShortAndClean("Hello there.\nSecond line"))
        #expect(!CleanupDecider.isShortAndClean("the the report"))
        #expect(!CleanupDecider.isShortAndClean("one two three four five six seven eight nine ten"))
        #expect(!CleanupDecider.isShortAndClean("one two three four five six seven eight nine ten eleven"))
        #expect(!CleanupDecider.isShortAndClean("   "))
    }

    @Test func detectsDisfluenciesAndLongUnpunctuatedRuns() {
        #expect(CleanupDecider.needsAICleanup("The the report is ready"))
        #expect(CleanupDecider.needsAICleanup("I um think so"))
        #expect(CleanupDecider.needsAICleanup("one two three four five six seven eight nine ten eleven twelve thirteen fourteen"))
        #expect(!CleanupDecider.needsAICleanup("one two three four five six seven eight nine ten eleven twelve thirteen fourteen."))
        #expect(!CleanupDecider.needsAICleanup("I need to think about this."))
        #expect(!CleanupDecider.needsAICleanup(""))
        #expect(!CleanupDecider.needsAICleanup("   "))
    }
}

@Suite("Script converter")
struct ScriptConverterTests {
    @Test func detectsIndicScripts() {
        #expect(ScriptConverter.containsIndicScript("नमस्ते"))
        #expect(ScriptConverter.containsIndicScript("আমার নাম"))
        #expect(ScriptConverter.containsDevanagari("मेरा नाम"))
        #expect(!ScriptConverter.containsDevanagari("আমার নাম"))
        #expect(ScriptConverter.containsBengali("আমার নাম"))
        #expect(!ScriptConverter.containsBengali("मेरा नाम"))
        #expect(!ScriptConverter.containsIndicScript("Hello, world!"))
        #expect(ScriptConverter.containsLatinLetters("Hello"))
        #expect(!ScriptConverter.containsLatinLetters("नमस्ते"))
        #expect(ScriptConverter.indicCharacterCount("a नम b") == 2)
        #expect(ScriptConverter.indicCharacterCount("plain") == 0)
    }

    @Test func latinizeLeavesLatinTextUntouched() {
        let text = "Send the report to Rohan on GitHub by 5 pm."
        #expect(ScriptConverter.latinize(text) == text)
        #expect(ScriptConverter.apply(.native, to: "मेरा नाम Ananya है") == "मेरा नाम Ananya है")
    }

    @Test func latinizeRomanizesIndicRuns() {
        let hindi = ScriptConverter.latinize("Hello नमस्ते world")
        #expect(!ScriptConverter.containsIndicScript(hindi))
        #expect(hindi.hasPrefix("Hello "))
        #expect(hindi.hasSuffix(" world"))
        #expect(hindi.lowercased().contains("namast"))

        let bengali = ScriptConverter.latinize("আমার নাম Ananya")
        #expect(!ScriptConverter.containsIndicScript(bengali))
        #expect(bengali.contains("Ananya"))
        #expect(bengali.lowercased().contains("amar"))

        let mixed = ScriptConverter.apply(.latin, to: "मेरा नाम Ananya है")
        #expect(!ScriptConverter.containsIndicScript(mixed))
        #expect(mixed.contains("Ananya"))
    }
}

@Suite("Model output cleanup")
struct ModelOutputTests {
    @Test func stripsWhitespaceBOMAndCodeFences() {
        #expect(ModelOutput.clean("  hello  \n") == "hello")
        #expect(ModelOutput.clean("\u{FEFF}hello") == "hello")
        #expect(ModelOutput.clean("```\nhello\n```") == "hello")
        #expect(ModelOutput.clean("```text\nhello\nworld\n```\n") == "hello\nworld")
        #expect(ModelOutput.clean("```\nunclosed") == "```\nunclosed")
        #expect(ModelOutput.clean("Use ```code``` inline") == "Use ```code``` inline")
    }
}
