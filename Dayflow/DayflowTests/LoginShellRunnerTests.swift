import XCTest

@testable import Dayflow

final class LoginShellRunnerTests: XCTestCase {
  func testDrainsLargeStdoutAndStderrWhileRunning() {
    let result = LoginShellRunner.run(
      """
      /usr/bin/awk 'BEGIN {
        for (i = 0; i < 40000; i++) {
          print "output"
          print "error" > "/dev/stderr"
        }
      }'
      """,
      timeout: 5)

    XCTAssertEqual(result.exitCode, 0)
    XCTAssertEqual(result.stdout, String(repeating: "output\n", count: 40000))
    XCTAssertEqual(result.stderr, String(repeating: "error\n", count: 40000))
  }

  func testPreservesNonzeroExitAndFinalOutput() {
    let result = LoginShellRunner.run(
      "printf 'final output'; printf 'final error' >&2; exit 7", timeout: 5)

    XCTAssertEqual(result.exitCode, 7)
    XCTAssertEqual(result.stdout, "final output")
    XCTAssertEqual(result.stderr, "final error")
  }

  func testTimeoutReturnsPromptlyWithDescendantHoldingPipesOpen() {
    _ = ShellEnvironment.shared.current()
    let started = Date()
    let result = LoginShellRunner.run(
      "printf 'partial output'; printf 'partial error' >&2; /bin/sleep 2 & wait",
      timeout: 0.15)

    XCTAssertEqual(result.exitCode, -2)
    XCTAssertEqual(result.stdout, "")
    XCTAssertEqual(result.stderr, "Command timed out after 0s")
    XCTAssertLessThan(Date().timeIntervalSince(started), 1.5)
  }
}
