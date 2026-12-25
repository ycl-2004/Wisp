import XCTest
@testable import Wisp

/// An answer that is still being generated: what reaches the disk while it is, and how often its
/// text reaches the interface.
///
/// Nonisolated entry points hopping through `onMainActor`, like the other store tests, so the file
/// runs in the Linux harness as well.
final class StreamingAnswerTests: XCTestCase {
    func testAnswerInProgressIsNeverSavedAsFinished() throws { try onMainActor { try self.impl_testAnswerInProgressIsNeverSavedAsFinished() } }
    func testUnrelatedSaveWhileGeneratingKeepsThePlaceholderOffDisk() throws { try onMainActor { try self.impl_testUnrelatedSaveWhileGeneratingKeepsThePlaceholderOffDisk() } }
    func testLoadingDropsAnEmptyAnswerLeftByAnEarlierBuild() throws { try onMainActor { try self.impl_testLoadingDropsAnEmptyAnswerLeftByAnEarlierBuild() } }
    func testCoalescerPublishesTheFirstChunkAtOnceAndHoldsTheRestForAnInterval() throws { try onMainActor { self.impl_testCoalescerPublishesTheFirstChunkAtOnceAndHoldsTheRestForAnInterval() } }

    // MARK: - What is written while an answer is being generated

    @MainActor
    private func saved(_ file: URL) throws -> [Message] {
        try JSONDecoder.iso8601.decode(ConversationFile.self, from: Data(contentsOf: file)).conversations.flatMap(\.messages)
    }

    /// Quitting, crashing or losing power mid-answer must not leave an empty answer that "thinks"
    /// forever, nor half an answer that reads as a finished one.
    @MainActor
    private func impl_testAnswerInProgressIsNeverSavedAsFinished() throws {
        try withStore { store, file, _ in
            let conversation = try XCTUnwrap(store.createNew())
            store.append(Message(role: .user, text: "问题"), to: conversation.id)
            let answer = Message(role: .assistant, text: "")
            store.appendStreaming(answer, to: conversation.id)

            XCTAssertEqual(store.active?.messages.map(\.text), ["问题", ""], "the placeholder shows in the panel")
            XCTAssertEqual(try saved(file).map(\.text), ["问题"], "and is not written")

            store.updateStreaming(text: "说到一半", messageID: answer.id, in: conversation.id)
            store.flush()
            XCTAssertEqual(store.active?.messages.last?.text, "说到一半")
            XCTAssertEqual(try saved(file).map(\.text), ["问题", Message.markedIncomplete("说到一半")])

            store.updateStreaming(text: "说完了", messageID: answer.id, in: conversation.id, persistNow: true)
            XCTAssertEqual(try saved(file).map(\.text), ["问题", "说完了"])
        }
    }

    /// Any save can happen mid-answer: here the user starts another conversation.
    @MainActor
    private func impl_testUnrelatedSaveWhileGeneratingKeepsThePlaceholderOffDisk() throws {
        try withStore { store, file, _ in
            let conversation = try XCTUnwrap(store.createNew())
            store.append(Message(role: .user, text: "问题"), to: conversation.id)
            store.appendStreaming(Message(role: .assistant, text: ""), to: conversation.id)
            _ = try XCTUnwrap(store.createNew())
            XCTAssertEqual(try saved(file).map(\.text), ["问题"])
        }
    }

    /// Files written before the placeholder stayed off disk can end in one.
    @MainActor
    private func impl_testLoadingDropsAnEmptyAnswerLeftByAnEarlierBuild() throws {
        let raw = Data(#"""
        {"version":1,"conversations":[{"messages":[
          {"role":"user","text":"问题"},{"role":"assistant","text":"回答"},
          {"role":"user","text":"追问"},{"role":"assistant","text":""}]}]}
        """#.utf8)
        try withStore(prewritten: raw) { store, _, _ in
            XCTAssertNil(store.loadIssue)
            XCTAssertEqual(store.conversations.first?.messages.map(\.text), ["问题", "回答", "追问"])
        }
    }

    // MARK: - How often the text reaches the interface

    @MainActor
    private func impl_testCoalescerPublishesTheFirstChunkAtOnceAndHoldsTheRestForAnInterval() {
        var published: [String] = []
        let coalescer = StreamCoalescer(interval: 0.04) { published.append($0) }
        coalescer.append("a", now: 10)
        XCTAssertEqual(published, ["a"], "the first words appear without waiting")
        coalescer.append("b", now: 10.01)
        coalescer.append("c", now: 10.03)
        XCTAssertEqual(published, ["a"], "chunks inside the interval wait")
        coalescer.append("d", now: 10.05)
        XCTAssertEqual(published, ["a", "abcd"])
        coalescer.append("e", now: 10.06)
        XCTAssertEqual(coalescer.text, "abcde", "the full text is always available to whoever finishes the answer")
        coalescer.flush(now: 10.07)
        XCTAssertEqual(published, ["a", "abcd", "abcde"])
        coalescer.flush(now: 10.2)
        XCTAssertEqual(published.count, 3, "nothing new, nothing published")
    }

    /// The last chunks of a burst must not wait for a next chunk that may be seconds away.
    func testCoalescerDeliversHeldChunksWithoutAnotherChunkArriving() async throws {
        let probe = await MainActor.run { CoalescerProbe(interval: 0.02) }
        await MainActor.run {
            probe.coalescer.append("a")
            probe.coalescer.append("b")
            probe.coalescer.append("c")
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let published = await MainActor.run { probe.published }
        XCTAssertEqual(published, ["a", "abc"])
    }

    /// Once the answer is settled, a held chunk must not be written over the settled text.
    func testStoppedCoalescerPublishesNothingMore() async throws {
        let probe = await MainActor.run { CoalescerProbe(interval: 0.02) }
        await MainActor.run {
            probe.coalescer.append("a")
            probe.coalescer.append("b")
            probe.coalescer.stop()
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let (published, text) = await MainActor.run { (probe.published, probe.coalescer.text) }
        XCTAssertEqual(published, ["a"])
        XCTAssertEqual(text, "ab")
    }
}

@MainActor
private final class CoalescerProbe {
    private(set) var published: [String] = []
    private(set) lazy var coalescer = StreamCoalescer(interval: interval) { [weak self] in self?.published.append($0) }
    private let interval: TimeInterval

    init(interval: TimeInterval) { self.interval = interval }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
