// FileTextCodec.swift
// Encoding policy (rules.md §7 / todo「編碼：UTF-8 為主」): file text is
// UTF-8. Decoding is STRICT: non-UTF-8 bytes are an error, never silently
// replaced with U+FFFD, so a garbled string can never be saved back.

import Foundation

public enum FileTextCodecError: Error, Equatable, LocalizedError {
    /// Data is not valid UTF-8; refuse to decode (do not garble).
    case notUTF8(byteCount: Int)

    public var errorDescription: String? {
        switch self {
        case .notUTF8(let count):
            return "檔案內容不是有效的 UTF-8（\(count) bytes），已拒絕解碼以避免亂碼存回。"
        }
    }
}

public enum FileTextCodec {
    /// Strict UTF-8 decode. Throws `.notUTF8` when any byte sequence is
    /// invalid UTF-8 (no lossy replacement, no U+FFFD substitution).
    public static func decode(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else {
            throw FileTextCodecError.notUTF8(byteCount: data.count)
        }
        return text
    }

    /// True when `data` is valid UTF-8 (empty data is valid).
    public static func isValidUTF8(_ data: Data) -> Bool {
        data.isEmpty || String(data: data, encoding: .utf8) != nil
    }

    /// Encode text for storage/transfer: always UTF-8, no BOM.
    public static func encode(_ text: String) -> Data {
        Data(text.utf8)
    }
}
