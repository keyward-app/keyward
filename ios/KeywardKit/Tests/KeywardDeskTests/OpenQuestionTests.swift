#if os(macOS)
import Testing
@testable import KeywardDesk

@MainActor @Suite struct OpenQuestionTests {
    private let question = OpenQuestion()

    @Test func theAnswerGoesToWhoAsked() async {
        #expect(await question.ask { question.answer(true, to: $0) })
        #expect(await !question.ask { question.answer(false, to: $0) })
    }

    /// The check of a password takes a while, and the person may have cancelled and asked for something else meanwhile.
    @Test func aLateAnswerDoesNotAnswerTheNextQuestion() async {
        var first = 0
        #expect(await !question.ask { first = $0; question.cancel() })
        let next = await question.ask {
            question.answer(true, to: first)
            question.answer(false, to: $0)
        }
        #expect(!next)
    }

    @Test func onlyTheFirstAnswerCounts() async {
        #expect(await !question.ask { question.answer(false, to: $0); question.answer(true, to: $0) })
    }

    @Test func aNewQuestionCancelsTheOneThatWaits() async {
        var shown: CheckedContinuation<Void, Never>?
        var waiting: Task<Bool, Never>?
        await withCheckedContinuation { up in
            shown = up
            waiting = Task { await question.ask { _ in shown?.resume() } }
        }
        #expect(await question.ask { question.answer(true, to: $0) })
        #expect(await waiting?.value == false)
    }
}
#endif
