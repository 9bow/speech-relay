import CoreAudio
import Testing
@testable import Receiver

struct ReceiverTests {
    @Test func silentBuffersStartTheCountdownButMissingBuffersDoNot() throws {
        var window = InputWindow()
        for _ in 0..<9 { #expect(try window.poll(received: false) == nil) }
        for tick in 0..<100 {
            #expect(!window.finished)
            #expect(try window.poll(received: true) == 20 - tick / 5)
        }
        #expect(window.finished)
    }

    @Test(arguments: [true, false])
    func noCallbacksFailEvenIfTheDeviceOpened(started: Bool) throws {
        var window = InputWindow()
        if started { _ = try window.poll(received: true) }
        for _ in 0..<9 { _ = try window.poll(received: false) }
        #expect(throws: ReceiverError.self) { try window.poll(received: false) }
    }

    @Test func onlyMachTimeoutRetriesOnce() async throws {
        var attempts = 0
        try await retryTimedOutOpen {
            attempts += 1
            if attempts == 1 { throw ReceiverError(status: MACH_RCV_TIMED_OUT) }
        }
        #expect(attempts == 2)
        for code in [MACH_RCV_TIMED_OUT, kAudioHardwareIllegalOperationError] {
            attempts = 0
            await #expect(throws: ReceiverError.self) {
                try await retryTimedOutOpen {
                    attempts += 1
                    throw ReceiverError(status: code)
                }
            }
            #expect(attempts == (code == MACH_RCV_TIMED_OUT ? 2 : 1))
        }
    }

    @Test func cancellingAStalledAttemptPreventsReopening() async {
        let task = Task {
            var attempts = 0
            do {
                try await retryTimedOutOpen {
                    attempts += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw ReceiverError(status: MACH_RCV_TIMED_OUT)
                }
            } catch is CancellationError {
                return attempts
            } catch {}
            return -1
        }
        #expect(await task.value == 1)
    }
}
