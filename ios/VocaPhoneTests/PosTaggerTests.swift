import Foundation
import Testing

/// `assets/grammar/pos_fixtures.json`, written by `tools/writing-tagger/fixtures.py`
/// from the reference tagger: the hash and every tag must match it exactly.
/// Mirrors `PosTaggerTest.kt`.
struct PosTaggerTests {
    nonisolated(unsafe) static let document: [String: Any] = try! JSONSerialization.jsonObject(
        with: Data(contentsOf: WritingCheckTests.root.appendingPathComponent("grammar/pos_fixtures.json"))
    ) as! [String: Any]

    @Test func hashesMatchTheReference() {
        for c in Self.document["fnv"] as! [[String: String]] {
            #expect(String(format: "%016llx", PosTagger.fnv(c["text"]!)) == c["hash"], "\(c["text"]!)")
        }
    }

    @Test func everySentenceIsTaggedAsTheReferenceTagsIt() {
        let tagger = WritingCheckTests.tagger
        let cases = Self.document["cases"] as! [[String: Any]]
        #expect(cases.count >= 20)
        for c in cases {
            let text = c["text"] as! String
            let words = c["words"] as! [String]
            #expect(WritingText.tokenize(text).map(\.text) == words, "\(text)")
            #expect(tagger.tag(words) == c["tags"] as! [String], "\(text)")
        }
    }

    /// The app keeps one tagger for every dictation, and the two passes of Fix
    /// grammar ask it at once: each still gets the reference tags.
    @Test func oneTaggerAnswersSeveralCallersAtOnce() async {
        let tagger = WritingCheckTests.tagger
        let cases = (Self.document["cases"] as! [[String: Any]]).map {
            (words: $0["words"] as! [String], tags: $0["tags"] as! [String])
        }
        let wrong = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask { cases.count { tagger.tag($0.words) != $0.tags } }
            }
            return await group.reduce(0, +)
        }
        #expect(wrong == 0)
    }

    /// Kept for the life of the process, which the keyboard extension has no
    /// memory for: the app's instance stays out of everything it compiles.
    @Test func theKeyboardNeverKeepsATagger() throws {
        let ios = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var read = 0
        for directory in ["VocaPhoneKeyboard", "VocaPhoneShared"] {
            let files = FileManager.default.enumerator(
                at: ios.appendingPathComponent(directory), includingPropertiesForKeys: nil
            )
            while let file = files?.nextObject() as? URL {
                guard file.pathExtension == "swift" else { continue }
                read += 1
                let source = try String(contentsOf: file, encoding: .utf8)
                #expect(!source.contains("appShared"), "\(file.lastPathComponent)")
            }
        }
        #expect(read > 50)
    }
}
