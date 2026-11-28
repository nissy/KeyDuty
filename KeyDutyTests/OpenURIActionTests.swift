import CoreGraphics
import XCTest
@testable import KeyDuty

@MainActor
final class OpenURIActionTests: XCTestCase {
    private let address = "example-app://actions/run?item=42#result"

    func testActionValidatesAndRestoresURIsWithAnOptionalName() throws {
        let uriAction = OpenURIAction(uri: " \(address) ", name: " Kippleの履歴を開く ")
        let action = KeyAction.openURI(uriAction)
        XCTAssertTrue(action.isValid)
        XCTAssertEqual(uriAction.url?.absoluteString, address)
        XCTAssertEqual(action.displayName, "Kippleの履歴を開く")
        XCTAssertEqual(OpenURIAction(uri: address, name: nil).displayName, L10n.text("action.openURI"))
        XCTAssertEqual(
            try JSONDecoder().decode(KeyAction.self, from: JSONEncoder().encode(action)), action
        )
        for address in ["", "/relative/path", "missing scheme"] {
            XCTAssertFalse(KeyAction.openURI(OpenURIAction(uri: address, name: nil)).isValid)
        }
        for address in ["https://example.com", "mailto:person@example.com"] {
            XCTAssertTrue(KeyAction.openURI(OpenURIAction(uri: address, name: nil)).isValid)
        }
    }

    func testOrdinaryKeyOpensURIOnceOnRelease() async throws {
        let suite = "OpenURIActionTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments = [
            KeyAssignment(sourceKeyCode: 0, action: .openURI(OpenURIAction(uri: address, name: nil)))
        ]
        let opened = expectation(description: "URI opened")
        opened.assertForOverFulfill = true
        var urls: [URL] = []
        let monitor = KeyMonitor(
            preferences: preferences, sender: try KeySender(canPostEvents: { false }),
            openURI: { url in
                urls.append(url)
                opened.fulfill()
                return true
            },
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )
        defer { monitor.stop() }
        for repeatKey in [false, true] {
            let press = try event(down: true)
            press.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
            XCTAssertNil(monitor.handle(type: .keyDown, event: press))
        }
        XCTAssertTrue(urls.isEmpty)
        XCTAssertNil(monitor.handle(type: .keyUp, event: try event(down: false)))
        XCTAssertNotNil(monitor.handle(type: .keyUp, event: try event(down: false)))
        await fulfillment(of: [opened], timeout: 1)
        XCTAssertEqual(urls.map(\.absoluteString), [address])
    }

    private func event(down: Bool) throws -> CGEvent {
        try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down))
    }
}
