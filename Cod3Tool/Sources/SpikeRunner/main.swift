//
//  main.swift
//  SpikeRunner
//
//  Phase 0, Spike 1: minimal SSH client CI evidence.
//  Connects to a local SSH server, runs `echo hello`, and prints the result.
//  Prints `SPIKE1 PASS` on success, `SPIKE1 FAIL` + exit(1) otherwise.
//
//  Usage:
//    SpikeRunner [--host H] [--port P] [--user U] [--key PATH] [--command CMD]
//

import Foundation
import Cod3ToolCore
import Cod3ToolSSH

// MARK: - Argument parsing

struct Options {
    var host: String = "127.0.0.1"
    var port: UInt16 = 2222
    var user: String = "cod3"
    var key: String? = nil
    var command: String = "echo hello"
}

func parseOptions(_ args: [String]) -> Options {
    var options = Options()
    var i = 1
    while i < args.count {
        switch args[i] {
        case "--host":
            i += 1
            guard i < args.count else { fatal("--host requires a value") }
            options.host = args[i]
        case "--port":
            i += 1
            guard i < args.count, let port = UInt16(args[i]) else {
                fatal("--port requires a numeric value")
            }
            options.port = port
        case "--user":
            i += 1
            guard i < args.count else { fatal("--user requires a value") }
            options.user = args[i]
        case "--key":
            i += 1
            guard i < args.count else { fatal("--key requires a value") }
            options.key = args[i]
        case "--command":
            i += 1
            guard i < args.count else { fatal("--command requires a value") }
            options.command = args[i]
        default:
            fatal("unknown argument: \(args[i])")
        }
        i += 1
    }
    return options
}

func fatal(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("error: \(message)\n".utf8)))
    exit(2)
}

// MARK: - Key path resolution

/// Default key location: prefer /tmp (CI Linux), fall back to %TEMP% (Windows).
func defaultKeyPath() -> String {
    let fileName = "cod3tool-spike/user_ed25519"
    let candidates = [
        "/tmp/\(fileName)",
        FileManager.default.temporaryDirectory.appendingPathComponent(fileName).path,
    ]
    for candidate in candidates where FileManager.default.fileExists(atPath: candidate) {
        return candidate
    }
    // Nothing exists yet; return the Linux path so the error message is sane.
    return candidates[0]
}

// MARK: - Main

let options = parseOptions(CommandLine.arguments)

let keyPath = options.key ?? defaultKeyPath()
guard let pem = try? String(contentsOfFile: keyPath, encoding: .utf8) else {
    print("SPIKE1 FAIL")
    FileHandle.standardError.write(Data(("error: cannot read private key at \(keyPath)\n".utf8)))
    exit(1)
}

let transport = TCPTransport(endpoint: TCPEndpoint(host: options.host, port: options.port))
let credentials = SSHCredentials(username: options.user, privateKeyPEM: pem)
let client = try SSHClient(
    transport: transport,
    credentials: credentials,
    hostKeyPolicy: .trustOnFirstUse
)

do {
    try await client.connect()
    let result = try await client.exec(options.command)
    try? await client.close()

    let stdout = String(decoding: result.stdout, as: UTF8.self)
    let stderr = String(decoding: result.stderr, as: UTF8.self)
    print("EXIT_CODE \(result.exitCode)")
    print("STDOUT \(stdout)")
    print("STDERR \(stderr)")

    if result.exitCode == 0 && stdout.contains("hello") {
        print("SPIKE1 PASS")
    } else {
        print("SPIKE1 FAIL")
        exit(1)
    }
} catch {
    try? await client.close()
    print("SPIKE1 FAIL")
    FileHandle.standardError.write(Data(("error: \(error)\n".utf8)))
    exit(1)
}
