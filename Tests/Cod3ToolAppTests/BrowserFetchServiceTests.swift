// BrowserFetchServiceTests.swift
// Browser tab (Butter 2027-01-02): address normalization, cod3fetch
// request encoding, response/error parsing with a fake exec.

import XCTest
@testable import Cod3ToolApp

final class BrowserFetchServiceTests: XCTestCase {
    func testNormalizeLocalhostDevServer() {
        XCTAssertEqual(
            BrowserFetchService.normalizeAddress("localhost:3000")?.absoluteString,
            "http://localhost:3000"
        )
        XCTAssertEqual(
            BrowserFetchService.normalizeAddress("localhost:5173/admin")?.absoluteString,
            "http://localhost:5173/admin"
        )
        XCTAssertEqual(
            BrowserFetchService.normalizeAddress("127.0.0.1:8080")?.absoluteString,
            "http://127.0.0.1:8080"
        )
        XCTAssertEqual(
            BrowserFetchService.normalizeAddress("192.168.1.10:3000")?.absoluteString,
            "http://192.168.1.10:3000"
        )
    }

    func testNormalizeDomainsAndSearch() {
        XCTAssertEqual(
            BrowserFetchService.normalizeAddress("example.com")?.absoluteString,
            "https://example.com"
        )
        XCTAssertEqual(
            BrowserFetchService.normalizeAddress("https://example.com/a")?.absoluteString,
            "https://example.com/a"
        )
        let search = BrowserFetchService.normalizeAddress("swiftui 教學")
        XCTAssertEqual(search?.host, "duckduckgo.com")
        XCTAssertNil(BrowserFetchService.normalizeAddress("   "))
    }

    func testFetchEncodesRequestAndParsesResponse() async throws {
        var captured: String?
        let body = Data("<h1>hi</h1>".utf8).base64EncodedString()
        let json = """
        {"status":200,"headers":{"Content-Type":"text/html; charset=utf-8"},\
        "bodyBase64":"\(body)"}
        """
        let service = BrowserFetchService(exec: { command in
            captured = command
            return (0, Data(json.utf8), "")
        })
        let response = try await service.fetch(
            BrowserFetchRequest(url: "http://localhost:3000/")
        )
        XCTAssertEqual(response.status, 200)
        XCTAssertEqual(response.mimeType, "text/html")
        XCTAssertEqual(String(decoding: response.body, as: UTF8.self), "<h1>hi</h1>")
        XCTAssertTrue(captured?.hasPrefix("cod3fetch ") ?? false)
        // The argument is base64url JSON carrying the target URL.
        let arg = String(captured!.dropFirst("cod3fetch ".count))
        var b64 = arg.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        let decoded = try JSONDecoder().decode(
            BrowserFetchRequest.self, from: Data(base64Encoded: b64)!
        )
        XCTAssertEqual(decoded.url, "http://localhost:3000/")
        XCTAssertEqual(decoded.method, "GET")
    }

    func testFetchSurfacesChineseAgentError() async {
        let json = """
        {"status":0,"headers":{},"bodyBase64":"",\
        "error":"連不上 localhost:3000：電腦上這個 port 沒有網站"}
        """
        let service = BrowserFetchService(exec: { _ in (1, Data(json.utf8), "") })
        do {
            _ = try await service.fetch(BrowserFetchRequest(url: "http://localhost:3000/"))
            XCTFail("expected throw")
        } catch let error as BrowserFetchError {
            XCTAssertTrue(error.errorDescription?.contains("沒有網站") ?? false)
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    func testSchemeMappingRoundTrip() {
        let real = URL(string: "http://localhost:3000/a?b=1")!
        let scheme = BrowserURLMapping.schemeURL(for: real)
        XCTAssertEqual(scheme.absoluteString, "cod3http://localhost:3000/a?b=1")
        XCTAssertEqual(BrowserURLMapping.realURL(for: scheme), real)
    }
}
