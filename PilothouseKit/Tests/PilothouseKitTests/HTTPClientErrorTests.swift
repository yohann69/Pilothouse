import Foundation
import Testing
@testable import PilothouseKit

/// Answers every request to host `hostcheck.test` like SABnzbd does for a non-whitelisted hostname.
final class HostnameRejectStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "hostcheck.test" || request.url?.host == "badkey.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = request.url?.host == "hostcheck.test"
            ? "Access denied - Hostname verification failed: https://sabnzbd.org/hostname-check"
            : "API Key Incorrect"
        let resp = HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Suite("HTTP client errors", .serialized)
struct HTTPClientErrorTests {
    init() { HTTPClient.testProtocolClasses = [HostnameRejectStub.self] }

    @Test func hostnameWhitelistIsExplained() async {
        defer { HTTPClient.testProtocolClasses = [] }
        let c = HTTPClient(config: ServiceConfig(kind: .sabnzbd, name: "SABnzbd", url: "http://hostcheck.test:8080", apiKey: "k"))
        do { _ = try await c.send(.get, "/api"); Issue.record("expected an error") } catch {
            #expect(error.localizedDescription.contains("host whitelist"))
            #expect(error.localizedDescription.contains("hostcheck.test"))
        }
    }

    @Test func plain403StillBlamesCredentials() async {
        defer { HTTPClient.testProtocolClasses = [] }
        let c = HTTPClient(config: ServiceConfig(kind: .sabnzbd, name: "SABnzbd", url: "http://badkey.test:8080", apiKey: "k"))
        do { _ = try await c.send(.get, "/api"); Issue.record("expected an error") } catch {
            #expect(error.localizedDescription.contains("check the API key"))
        }
    }
}
