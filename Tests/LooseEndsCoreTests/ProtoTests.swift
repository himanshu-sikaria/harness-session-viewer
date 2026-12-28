import XCTest
@testable import LooseEndsCore

final class ProtoTests: XCTestCase {
    func testKnownMessage() throws {
        // 1: 300, 2: { 1: 5, 3: "hi" }, 5: four fixed bytes
        let data = Data([0x08, 0xAC, 0x02, 0x12, 0x06, 0x08, 0x05, 0x1A, 0x02, 0x68, 0x69, 0x2D, 1, 2, 3, 4])
        // Two deep: "hi" itself happens to read as a message, which is why callers name exact paths.
        let fields = try XCTUnwrap(Proto.fields(data, maxDepth: 2))
        XCTAssertEqual(fields.map(\.path), [[1], [2], [2, 1], [2, 3], [5]])
        XCTAssertEqual(fields.map(\.value), [.int(300), .bytes(data[5..<11]), .int(5), .bytes(Data("hi".utf8)), .bytes(Data([1, 2, 3, 4]))])
        XCTAssertEqual(Proto.fields(data, maxDepth: 1)?.map(\.path), [[1], [2], [5]])
    }

    func testBadBytesReturnNil() {
        XCTAssertNil(Proto.fields(Data(), maxDepth: 3))
        XCTAssertNil(Proto.fields(Data([0x08]), maxDepth: 3))                       // no value
        XCTAssertNil(Proto.fields(Data([0x12, 0x06, 0x08]), maxDepth: 3))           // cut off
        XCTAssertNil(Proto.fields(Data([0x00, 0x01]), maxDepth: 3))                 // field zero
        XCTAssertNil(Proto.fields(Data([0x0B]), maxDepth: 3))                       // a retired type
        XCTAssertNil(Proto.fields(Data(repeating: 0xFF, count: 30), maxDepth: 3))   // a number that never ends
        XCTAssertNil(Proto.fields(Data([0x12] + [UInt8](repeating: 0xFF, count: 9) + [0x01]), maxDepth: 3))   // an impossible length
    }

    func testRandomBytesNeverCrash() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<5000 {
            _ = Proto.fields(Data((0..<Int.random(in: 0...60)).map { _ in UInt8.random(in: 0...255, using: &random) }), maxDepth: 5)
        }
    }
}
