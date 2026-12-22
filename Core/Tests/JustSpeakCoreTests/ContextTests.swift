import Foundation
import Testing
@testable import JustSpeakCore

@Suite("Vocabulary and tone")
struct ContextTests {
    @Test func vocabularyPutsDictionaryThenNameLikeContextTokens() {
        let dictionary = [
            DictionaryEntry(source: "open ai", replacement: "OpenAI", enabled: true),
            DictionaryEntry(source: "old term", replacement: "Legacy", enabled: false),
            DictionaryEntry(source: "kubectl", replacement: "kubectl", enabled: true),
        ]
        let terms = VocabularyExtractor.extract(
            dictionary: dictionary,
            selectedText: "ask Ananya about GitHub and the API GPT4",
            surroundingText: "ping Bengaluru team at rahul@example.com or https://example.com",
            extras: ["Kubernetes"]
        )

        #expect(Array(terms.prefix(4)) == ["Kubernetes", "open ai", "OpenAI", "kubectl"])
        #expect(!terms.contains("old term"))
        #expect(!terms.contains("Legacy"))
        #expect(terms.contains("Ananya"))
        #expect(terms.contains("GitHub"))
        #expect(terms.contains("API"))
        #expect(terms.contains("GPT4"))
        #expect(terms.contains("Bengaluru"))
        #expect(!terms.contains("ask"))
        #expect(!terms.contains("about"))
        #expect(!terms.contains("the"))
        #expect(!terms.contains("rahul@example.com"))
        #expect(!terms.contains { $0.contains("@") || $0.contains("://") })
        // No duplicates, case-insensitively.
        #expect(Set(terms.map { $0.lowercased() }).count == terms.count)
    }

    @Test func vocabularyRespectsLimit() {
        let dictionary = [
            DictionaryEntry(source: "first", replacement: "First", enabled: true),
            DictionaryEntry(source: "second", replacement: "Second", enabled: true),
        ]
        let terms = VocabularyExtractor.extract(
            dictionary: dictionary,
            selectedText: "Ananya Rohan",
            extras: ["Extra"],
            limit: 2
        )
        #expect(terms == ["Extra", "first"])
    }

    @Test func vocabularyDeduplicatesCaseInsensitively() {
        let dictionary = [
            DictionaryEntry(source: "ananya", replacement: "Ananya", enabled: true),
            DictionaryEntry(source: "ANANYA", replacement: "Ananya", enabled: true),
        ]
        let terms = VocabularyExtractor.extract(
            dictionary: dictionary,
            selectedText: "Ananya is here",
            extras: ["ananya"]
        )
        #expect(terms == ["ananya"])
    }

    @Test func sanitizeRejectsUnsafeOrUnhelpfulTerms() {
        #expect(VocabularyExtractor.sanitize("  hello\u{0001}world  ") == "helloworld")
        #expect(VocabularyExtractor.sanitize("  Ananya  ") == "Ananya")
        #expect(VocabularyExtractor.sanitize("a") == nil)
        #expect(VocabularyExtractor.sanitize("   ") == nil)
        #expect(VocabularyExtractor.sanitize("rahul@example.com") == nil)
        #expect(VocabularyExtractor.sanitize("https://example.com") == nil)
        #expect(VocabularyExtractor.sanitize("path/to/file") == nil)
        #expect(VocabularyExtractor.sanitize("12345") == nil)
        #expect(VocabularyExtractor.sanitize(String(repeating: "a", count: VocabularyExtractor.maxTermLength + 1)) == nil)
        #expect(VocabularyExtractor.sanitize("open ai") == "open ai")
    }

    @Test func nameLikeTokensSkipCommonWords() {
        let tokens = VocabularyExtractor.nameLikeTokens(in: "The OpenAI API uses GPT4 on macOS with GitHub and Kubernetes.")
        #expect(tokens.contains("OpenAI"))
        #expect(tokens.contains("API"))
        #expect(tokens.contains("GPT4"))
        #expect(tokens.contains("GitHub"))
        #expect(tokens.contains("Kubernetes"))
        #expect(!tokens.contains("The"))
        #expect(!tokens.contains("uses"))
        #expect(!tokens.contains("with"))
    }

    @Test func toneDetectsKnownApps() {
        #expect(Tone.detect(bundleID: "com.apple.mail", appName: "Mail", windowTitle: nil) == .email)
        #expect(Tone.detect(bundleID: "com.microsoft.Outlook", appName: "Outlook", windowTitle: nil) == .email)
        #expect(Tone.detect(bundleID: "com.tinyspeck.slackmacgap", appName: "Slack", windowTitle: nil) == .chat)
        #expect(Tone.detect(bundleID: "net.whatsapp.WhatsApp", appName: "WhatsApp", windowTitle: nil) == .chat)
        #expect(Tone.detect(bundleID: "com.apple.dt.Xcode", appName: "Xcode", windowTitle: nil) == .code)
        #expect(Tone.detect(bundleID: "com.apple.Terminal", appName: "Terminal", windowTitle: nil) == .code)
        #expect(Tone.detect(bundleID: "com.microsoft.VSCode", appName: "Code", windowTitle: nil) == .code)
        #expect(Tone.detect(bundleID: "com.apple.Notes", appName: "Notes", windowTitle: nil) == .notes)
        #expect(Tone.detect(bundleID: "md.obsidian", appName: "Obsidian", windowTitle: nil) == .notes)
        #expect(Tone.detect(bundleID: "com.apple.finder", appName: "Finder", windowTitle: nil) == .neutral)
        #expect(Tone.detect(bundleID: nil, appName: "Some App", windowTitle: "Hello") == .neutral)
    }

    @Test func toneUsesBrowserWindowTitle() {
        #expect(Tone.detect(bundleID: "com.google.Chrome", appName: "Google Chrome", windowTitle: "Inbox - Gmail") == .email)
        #expect(Tone.detect(bundleID: "com.apple.Safari", appName: "Safari", windowTitle: "Slack - #general") == .chat)
        #expect(Tone.detect(bundleID: "company.thebrowser.Browser", appName: "Arc", windowTitle: "Design Doc - Google Docs") == .notes)
        #expect(Tone.detect(bundleID: "org.mozilla.firefox", appName: "Firefox", windowTitle: "Swift.org") == .neutral)
    }

    @Test func toneInstructionsDescribeDestinationWithoutAddingContent() {
        for tone in Tone.allCases {
            #expect(tone.cleanupInstruction.contains("Keep"))
            #expect(!tone.cleanupInstruction.isEmpty)
        }
        #expect(Tone.email.cleanupInstruction.contains("email"))
        #expect(Tone.chat.cleanupInstruction.contains("chat message"))
        #expect(Tone.code.cleanupInstruction.contains("identifiers"))
        #expect(Tone.notes.cleanupInstruction.contains("notes or a document"))
        #expect(Tone.neutral.cleanupInstruction.contains("natural tone"))
        #expect(Tone(rawValue: "email") == .email)
        #expect(AppTone.notes == Tone.notes)
    }
}
