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
    case lstat      = 7
    case fstat      = 8
    case setstat    = 9
    case fsetstat   = 10
    case opendir    = 11
    case readdir    = 12
    case remove     = 13
    case mkdir      = 14
    case rmdir      = 15
    case realpath   = 16
    case stat       = 17
    case rename     = 18
    case readlink   = 19
    case symlink    = 20
    case status     = 101
    case handle     = 102
    case data       = 103
    case name       = 104
    case attrs      = 105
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
    case badMessage       = 5
    case noConnection     = 6
    case connectionLost   = 7
    case notSupported     = 8
}

// MARK: - Attribute Flags

public struct SFTPAttrFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let size        = SFTPAttrFlags(rawValue: 0x0000_0001)
    public static let uidgid      = SFTPAttrFlags(rawValue: 0x0000_0002)
    public static let permissions = SFTPAttrFlags(rawValue: 0x0000_0004)
    public static let acmodtime   = SFTPAttrFlags(rawValue: 0x0000_0008)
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
