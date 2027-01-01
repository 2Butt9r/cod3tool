// CertificatePinning.swift
// TLS certificate pinning via the pairing QR code (DECISIONS.md section 19,
// decided 2027-01-02): the Taiwan FRP domain cannot get a publicly trusted
// certificate, so the signaling server uses a self-signed certificate and
// the phone trusts exactly one certificate — the one whose SHA-256
// fingerprint arrived in the pairing QR code (fp=...). No DuckDNS, no
// purchased domain, no ATS exception, no plaintext WS.
//
// Fingerprint format: SHA-256 of the leaf certificate DER, encoded
// base64url without padding (43 chars) so it fits a QR query value.
// Hex (with or without colons) is also accepted when parsing, for manual
// comparison against server logs.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

public enum CertificatePinning {
    /// SHA-256 fingerprint (base64url, no padding) of a certificate DER blob.
    public static func fingerprint(ofCertificateDER der: Data) -> String {
        SHA256.hash(der).base64URLEncodedString()
    }

    /// Normalize a fingerprint from a QR code / log line to base64url form.
    /// Accepts base64url, standard base64, and hex (colons/spaces ignored).
    /// Returns nil when the value is not a 32-byte SHA-256 fingerprint.
    public static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Hex form: 64 hex digits, optionally colon/space separated.
        let hexOnly = trimmed.filter { $0 != ":" && $0 != " " }
        if hexOnly.count == 64, hexOnly.allSatisfy({ $0.isHexDigit }) {
            var bytes = [UInt8]()
            var idx = hexOnly.startIndex
            while idx < hexOnly.endIndex {
                let next = hexOnly.index(idx, offsetBy: 2)
                guard let byte = UInt8(hexOnly[idx..<next], radix: 16) else { return nil }
                bytes.append(byte)
                idx = next
            }
            return Data(bytes).base64URLEncodedString()
        }
        // Base64 / base64url form.
        var b64 = trimmed.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), data.count == 32 else { return nil }
        return data.base64URLEncodedString()
    }

    /// True when `der` hashes to the pinned fingerprint. A malformed pin
    /// never matches (fail closed).
    public static func matches(certificateDER der: Data, pin: String) -> Bool {
        guard let normalized = normalize(pin) else { return false }
        return fingerprint(ofCertificateDER: der) == normalized
    }
}

#if canImport(Security)
/// URLSession delegate that accepts a TLS server trust only when the leaf
/// certificate matches the pinned fingerprint from the pairing QR code.
/// Anything else (no leaf, wrong fingerprint) is cancelled — fail closed,
/// with the Chinese error mapping in SignalingClient explaining it.
public final class PinnedCertificateDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let pin: String

    public init(pin: String) {
        self.pin = pin
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let der = SecCertificateCopyData(leaf) as Data
        if CertificatePinning.matches(certificateDER: der, pin: pin) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// Build a URLSession that pins `pin` when set; nil pin keeps the shared
/// session (default system validation, e.g. manual code entry before any
/// QR scan, or a future publicly trusted certificate).
public func makePinnedSession(pin: String?) -> URLSession {
    #if canImport(Security)
    if let pin, CertificatePinning.normalize(pin) != nil {
        return URLSession(
            configuration: .default,
            delegate: PinnedCertificateDelegate(pin: pin),
            delegateQueue: nil
        )
    }
    #endif
    return .shared
}
#else
public func makePinnedSession(pin: String?) -> URLSession {
    // Linux CI: no Security framework; pinning is verified by unit tests
    // on the fingerprint logic, enforcement happens on Apple platforms.
    .shared
}
#endif

/// Minimal SHA-256 (FIPS 180-4) so Cod3ToolCore needs no crypto dependency
/// on Linux CI. Verified against known vectors in CertificatePinningTests.
enum SHA256 {
    static func hash(_ data: Data) -> Data {
        var h: [UInt32] = [
            0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
            0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
        ]
        let k: [UInt32] = [
            0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
            0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
            0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
            0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
            0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
            0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
            0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
            0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
        ]
        var msg = [UInt8](data)
        let bitLen = UInt64(msg.count) * 8
        msg.append(0x80)
        while msg.count % 64 != 56 { msg.append(0) }
        for i in (0..<8).reversed() {
            msg.append(UInt8((bitLen >> UInt64(i * 8)) & 0xff))
        }
        func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        for chunkStart in stride(from: 0, to: msg.count, by: 64) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let j = chunkStart + i * 4
                w[i] = UInt32(msg[j]) << 24 | UInt32(msg[j + 1]) << 16
                    | UInt32(msg[j + 2]) << 8 | UInt32(msg[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1
                d = c; c = b; b = a; a = t1 &+ t2
            }
            h = [h[0] &+ a, h[1] &+ b, h[2] &+ c, h[3] &+ d,
                 h[4] &+ e, h[5] &+ f, h[6] &+ g, h[7] &+ hh]
        }
        var out = Data()
        for value in h {
            out.append(UInt8((value >> 24) & 0xff))
            out.append(UInt8((value >> 16) & 0xff))
            out.append(UInt8((value >> 8) & 0xff))
            out.append(UInt8(value & 0xff))
        }
        return out
    }
}
