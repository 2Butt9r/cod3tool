// SFTP protocol constants and message types (SSH File Transfer Protocol,
// draft-ietf-secsh-filexfer-02, version 3).
//
// All integers are big-endian on the wire. Strings are `uint32 length + bytes`.

import Foundation

// MARK: - Message Types

public enum SFTPType: UInt8, Sendable {
    case init_      = 1
    case version    = 2
    case open       = 3
    case close      = 4
    case read       = 5
    case write      = 6
    case fstat      = 7
    case setstat    = 8
    case fsetstat   = 9
    case opendir    = 10
    case readdir    = 11
    case remove     = 12
    case rename     = 13
    case link       = 14
    case realpath   = 15
    case canonicalize = 16
    case readlink   = 17
    case symlink    = 18
    case status     = 100
    case handle     = 101
    case data       = 102
    case name       = 103
    case attrs      = 104
    case extended   = 200
    case extendedReply = 201
}

// MARK: - Status Codes

public enum SFTPStatus: UInt32, Sendable {
    case success          = 0
    case endOfFile        = 1
    case noSuchFile       = 2
    case permissionDenied = 3
    case failure          = 4
    case notSupported     = 6
}

// MARK: - Attribute Flags

public struct SFTPAttrFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let size        = SFTPAttrFlags(rawValue: 0x0000_0001)
    public static let permissions = SFTPAttrFlags(rawValue: 0x0000_0002)
    public static let acmodtime   = SFTPAttrFlags(rawValue: 0x0000_0004)
    public static let uidgid      = SFTPAttrFlags(rawValue: 0x1000_0000)
    public static let extended    = SFTPAttrFlags(rawValue: 0x8000_0000)
}

// MARK: - File Attributes

public struct SFTPAttributes: Sendable, Equatable {
    public var flags: SFTPAttrFlags = []
    public var size: UInt64?
    public var uid: UInt32?
    public var gid: UInt32?
    public var permissions: UInt32?
    public var atime: UInt32?
    public var mtime: UInt32?

    public init() {}
}

// MARK: - Open Flags

public struct SFTPOpenFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let read       = SFTPOpenFlags(rawValue: 0x0000_0001)
    public static let write      = SFTPOpenFlags(rawValue: 0x0000_0002)
    public static let append     = SFTPOpenFlags(rawValue: 0x0000_0004)
    public static let create     = SFTPOpenFlags(rawValue: 0x0000_0008)
    public static let truncate   = SFTPOpenFlags(rawValue: 0x0000_0010)
    public static let exclusive  = SFTPOpenFlags(rawValue: 0x0000_0020)
}

// MARK: - Directory Entry

public struct SFTPDirectoryEntry: Sendable, Equatable {
    public let filename: String
    public let longentry: String
    public let attrs: SFTPAttributes
}

// MARK: - SFTP Errors

public struct SFTPErrors: Error {}

public struct SFTPStatusError: Error, CustomStringConvertible {
    public let code: SFTPStatus
    public let message: String

    public init(code: SFTPStatus, message: String) {
        self.code = code
        self.message = message
    }

    public var description: String { "SFTP status \(code): \(message)" }
}
