import Foundation
import Testing
@testable import Brim

@Test func processRunnerCollectsOutputAndEnforcesTimeouts() async {
    let echo = await ProcessRunner.run("/bin/echo", arguments: ["hello"], timeout: 5)
    #expect(echo.succeeded && echo.text == "hello")
    let large = await ProcessRunner.run("/bin/sh", arguments: ["-c", "head -c 300000 /dev/zero | tr '\\\\0' 'x'"], timeout: 5)
    #expect(large.succeeded && large.output.count == 300_000)
    let slow = await ProcessRunner.run("/bin/sleep", arguments: ["5"], timeout: 0.3)
    #expect(slow.timedOut && !slow.succeeded && slow.status != 0)
    let missing = await ProcessRunner.run("/nonexistent/tool", arguments: [], timeout: 1)
    #expect(!missing.succeeded)
}

@Test func processOutputLimitRejectsOverflowButKeepsExactFit() async {
    let fits = await ProcessRunner.run("/bin/echo", arguments: ["abc"], timeout: 5, outputLimit: 4)
    #expect(fits.succeeded && fits.output.count == 4)
    let overflow = await ProcessRunner.run("/bin/echo", arguments: ["abc"], timeout: 5, outputLimit: 3)
    #expect(!overflow.succeeded && overflow.output.isEmpty && !overflow.timedOut)
}

@Test func processRunnerWaitsForFinalBytesAfterParentExit() async {
    let result = await ProcessRunner.run("/bin/sh", arguments: ["-c", "(sleep 0.05; echo tail) & echo head"], timeout: 5)
    #expect(result.succeeded && result.text == "head\ntail")
}
