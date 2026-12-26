import XCTest
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import Kopair

private let publicKey = "c504df30-a2a7-40ed-942d-97c35fb4617f"
private let ok = Data(#"{"accepted":1,"rejected":0,"conversions":0}"#.utf8)

final class KopairTests: XCTestCase {
    func testLocalAssignment() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../tests/config.json").standardizedFileURL
        let data = try Data(contentsOf: file)
        let client = try Kopair(publishableKey: publicKey, defaults: .standard, now: {100}) { request in
            XCTAssertEqual(request.url?.lastPathComponent, "config")
            return (data, 200)
        }
        let loaded = await client.ready()
        XCTAssertTrue(loaded)
        try await client.setVisitor("user_123")
        for _ in 0..<100 {
            let d = try await client.getVariant("checkout", path: "/pay", context: ["country":"DE"])
            XCTAssertEqual(d?.variant, "B")
            XCTAssertTrue(d?.decisionID.contains("de65f47a-0c5c-974f-d0e1-70029a2cfced") == true)
        }
        let skip = try await client.getVariant("checkout", path: "/pay")
        XCTAssertNil(skip)
        try await client.setVisitor("a")
        let a = try await client.getVariant("checkout", path: "/pay", context: ["language":"ru","viewport":"mobile"])
        XCTAssertEqual(a?.variant, "A")
        await client.stopLocal()
        let stopped = try await client.getVariant("checkout", path: "/pay", context: ["country":"DE"])
        XCTAssertNil(stopped)
    }

    func testSignInUsesCurrentVisitor() async throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../tests/")
        let config = try Data(contentsOf: dir.appendingPathComponent("config.json"))
        let store = UserDefaults(suiteName: UUID().uuidString)!
        store.set(Data(#"{"visitor":"de65f47a-0c5c-974f-d0e1-70029a2cfced","identified":false,"session":"guest","manual":false,"last":0}"#.utf8), forKey: "kopair." + publicKey)
        let kp = try Kopair(publishableKey: publicKey, defaults: store, now: {100}, refreshInterval: 0) { request in
            if request.url?.lastPathComponent == "config" { return (config, 200) }
            if request.url?.lastPathComponent == "decide" {
                let payload = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String:Any]
                XCTAssertEqual(Set(payload.keys), ["experiment", "path", "context", "visitor_id"])
                XCTAssertEqual(payload["visitor_id"] as? String, "a")
                return (Data(#"{"variant":"A","decision_id":"signed"}"#.utf8), 200)
            }
            return (ok, 202)
        }
        let ready = await kp.ready()
        XCTAssertTrue(ready)
        let context = ["country":"DE"]
        let result = try await kp.getVariant("checkout", path: "/pay", context: context)
        XCTAssertEqual(result?.variant, "B")
        let shown = try XCTUnwrap(result)
        try await kp.exposure(shown)
        try await kp.identify("a")
        let account = try await kp.getVariant("checkout", path: "/pay", context: context)
        XCTAssertEqual(account?.variant, "A")
        let remote = try await kp.getVariantRemote("checkout", path: "/pay", context: context)
        XCTAssertEqual(remote?.variant, "A")
        await kp.reset()
        try await kp.setVisitor("a")
        let fresh = try await kp.getVariant("checkout", path: "/pay", context: context)
        XCTAssertEqual(fresh?.variant, "A")
        await kp.stopLocal()
    }

    func testIdentityEventsAndExperiments() async throws {
        let suite = UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let client = try Kopair(publishableKey: publicKey, defaults: store, now: {100}, autoRefresh: false) { req in
            XCTAssertEqual(req.httpMethod, "POST")
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer " + publicKey)
            XCTAssertEqual(req.url?.deletingLastPathComponent().absoluteString, "https://kopair.com/api/v1/mobile/ios/")
            let body = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
            switch req.url?.lastPathComponent {
            case "identify":
                XCTAssertNotNil(UUID(uuidString: body["anonymous_id"] as! String))
                XCTAssertNotNil(UUID(uuidString: body["session_id"] as! String))
                XCTAssertEqual(body["visitor_id"] as? String, "user_1")
            case "decide":
                XCTAssertEqual(body["path"] as? String, "/cart")
                XCTAssertEqual(body["variant"] as? String, "B")
                return (Data(#"{"variant":"B","decision_id":"signed"}"#.utf8), 200)
            case "exposure":
                XCTAssertEqual(body["decision_id"] as? String, "signed")
            case "track":
                XCTAssertEqual(body["event_id"] as? String, "event_123")
                XCTAssertEqual(body["session_id"] as? String, "visit_1")
                XCTAssertEqual(body["visitor_id"] as? String, "user_1")
                XCTAssertEqual(body["event"] as? String, "checkout")
            default: XCTFail("unexpected endpoint")
            }
            return (ok, 202)
        }
        let guest = await client.getContext()
        try await client.identify("user_1")
        let signedIn = await client.getContext()
        XCTAssertEqual(signedIn.visitorID, "user_1")
        XCTAssertEqual(guest.sessionID, signedIn.sessionID)
        let data = try JSONEncoder().encode(signedIn)
        XCTAssertEqual(try JSONDecoder().decode([String:String].self, from: data), ["visitorId": "user_1", "sessionId": guest.sessionID])
        try await client.setSession("visit_1")
        let receipt = try await client.track("checkout", eventID: "event_123")
        XCTAssertEqual(receipt.accepted, 1)
        let result = try await client.getVariantRemote("cart", path: "/cart", variant: "B")
        let decision = try XCTUnwrap(result)
        XCTAssertEqual(decision.variant, "B")
        try await client.exposure(decision)
        let restored = try Kopair(publishableKey: publicKey, defaults: store, now: {4000}, autoRefresh: false) { _ in (ok, 202) }
        let restoredID = await restored.sessionID
        let account = await restored.visitorID
        XCTAssertEqual(restoredID, "visit_1")
        XCTAssertEqual(account, "user_1")
        await client.reset()
        let fresh = await client.getContext()
        XCTAssertNotEqual(guest.visitorID, fresh.visitorID)
        XCTAssertNotEqual(fresh.sessionID, "visit_1")
        do { try await client.exposure(decision); XCTFail() } catch KopairError.staleDecision {}
    }

    func testPublishableKeyCompatibility() throws {
        XCTAssertThrowsError(try Kopair(publishableKey: publicKey, refreshInterval: -1))
        XCTAssertNoThrow(try Kopair(publishableKey: "kp_test_" + publicKey, autoRefresh: false))
        XCTAssertNoThrow(try Kopair(publishableKey: publicKey, autoRefresh: false))
        XCTAssertNoThrow(try Kopair(publishableKey: "kp_mobile_" + String(repeating: "a", count: 64), autoRefresh: false))
        for key in ["kp_live_" + String(repeating: "c", count: 48), publicKey + "x", "kp_mobile_bad", ""] {
            XCTAssertThrowsError(try Kopair(publishableKey: key))
        }
    }

    func testErrorsAndExpiry() async throws {
        XCTAssertThrowsError(try Kopair(publishableKey: "kp_secret_" + String(repeating: "b", count: 64)))
        let suite = UUID().uuidString
        let store = UserDefaults(suiteName: suite)!
        defer { store.removePersistentDomain(forName: suite) }
        let client = try Kopair(publishableKey: publicKey, defaults: store, now: {100}, autoRefresh: false) { req in
            if req.url?.lastPathComponent == "decide" {
                return (Data(#"{"variant":null,"decision_id":null}"#.utf8),200)
            }
            return (Data(#"{"error":"server_only"}"#.utf8),403)
        }
        let before = await client.sessionID
        let other = try Kopair(publishableKey: publicKey, defaults: store, now: {1900}, autoRefresh: false) { _ in (Data(),200) }
        let after = await other.sessionID
        XCTAssertNotEqual(before, after)
        let missing = try await client.getVariantRemote("checkout")
        XCTAssertNil(missing)
        do { try await client.track("purchase"); XCTFail() } catch KopairError.http(403, "server_only") {}
        do { _ = try await other.getVariantRemote("cart"); XCTFail() } catch KopairError.invalidResponse {}
        do { try await client.identify("a@example.org"); XCTFail() } catch KopairError.invalidInput {}
    }
}
