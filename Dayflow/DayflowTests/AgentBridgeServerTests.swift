import Darwin
import XCTest

@testable import Dayflow

final class AgentBridgeServerTests: XCTestCase {
  private var path: String!

  override func setUp() {
    super.setUp()
    path = "/tmp/dfbridge-\(UUID().uuidString.prefix(8)).sock"
  }

  override func tearDown() {
    unlink(path)
    super.tearDown()
  }

  func testStaleSocketFileIsNotLive() throws {
    let fd = try bindSocket(at: path)
    close(fd)

    XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    XCTAssertFalse(AgentBridgeServer.isSocketLive(at: path))
  }

  func testListeningSocketIsLive() throws {
    let fd = try bindSocket(at: path)
    defer { close(fd) }
    XCTAssertEqual(listen(fd, 4), 0)

    XCTAssertTrue(AgentBridgeServer.isSocketLive(at: path))
  }

  func testMissingSocketIsNotLive() {
    XCTAssertFalse(AgentBridgeServer.isSocketLive(at: path))
  }

  private func bindSocket(at path: String) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      path.utf8CString.withUnsafeBytes { buffer.copyBytes(from: $0.prefix(buffer.count)) }
    }
    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0 else {
      close(fd)
      throw XCTSkip("Could not bind test socket, errno \(errno)")
    }
    return fd
  }
}
