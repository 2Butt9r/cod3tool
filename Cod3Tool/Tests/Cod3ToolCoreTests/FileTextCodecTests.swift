// FileTextCodecTests.swift
// Strict UTF-8 policy tests (rules.md §7: 非 UTF-8 顯示錯誤、不亂碼存回).

import XCTest
@testable import Cod3ToolCore

final class FileTextCodecTests: XCTestCase {
    func testDecodesValidUTF8() throws {
        let text = "Hello 世界 emoji 🎉"
        XCTAssertEqual(try FileTextCodec.decode(Data(text.utf8)), text)
    }

    func testEmptyDataIsValid() throws {
        XCTAssertTrue(FileTextCodec.isValidUTF8(Data()))
        XCTAssertEqual(try FileTextCodec.decode(Data()), "")
    }

    func testRejectsInvalidUTF8() {
        // 0xFF / 0xFE are never valid UTF-8.
        let bad = Data([0x48, 0x69, 0xFF, 0xFE])
        XCTAssertFalse(FileTextCodec.isValidUTF8(bad))
        XCTAssertThrowsError(try FileTextCodec.decode(bad)) { error in
            XCTAssertEqual(error as? FileTextCodecError, .notUTF8(byteCount: 4))
        }
    }

    func testRejectsTruncatedMultiByteSequence() {
        // Leading byte of a 3-byte sequence without continuations.
        XCTAssertThrowsError(try FileTextCodec.decode(Data([0xE4, 0xB8])))
    }

    func testEncodeRoundTrip() {
        let text = "編碼 test 世界"
        XCTAssertEqual(String(decoding: FileTextCodec.encode(text), as: UTF8.self), text)
        XCTAssertEqual(try? FileTextCodec.decode(FileTextCodec.encode(text)), text)
    }
}
