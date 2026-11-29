import CoreGraphics
import XCTest
@testable import KeyDuty

@MainActor
final class OpenURIActionTests: XCTestCase {
    private let address = "example-app://actions/run?item=42#result"
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "OpenURIActionTests.\(UUID())"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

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
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments = [
            KeyAssignment(sourceKeyCode: 0, action: .openURI(OpenURIAction(uri: address, name: nil)))
        ]
        let opened = expectation(description: "URI opened")
        opened.assertForOverFulfill = true
        var urls: [URL] = []
        let monitor = try makeMonitor(preferences: preferences) { url in
            urls.append(url)
            opened.fulfill()
            return true
        }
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

    func testReloadingPreferencesKeepsTheSavedActionAndIgnoresAnInvalidURL() {
        let preferences = Preferences(defaults: defaults)
        let saved = KeyAssignment(sourceKeyCode: 0, action: .openURI(OpenURIAction(uri: address, name: "Open app")))
        let invalid = KeyAssignment(sourceKeyCode: 0, action: .openURI(OpenURIAction(uri: "/relative", name: nil)))
        preferences.keyAssignments = [saved, invalid]

        let restored = Preferences(defaults: defaults)
        XCTAssertEqual(restored.keyAssignments, [saved, invalid])
        XCTAssertEqual(restored.activeAssignments, [saved])
    }

    func testChangingURLWhileHeldOnlyOpensTheNewURLOnTheNextPress() async throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments = [
            KeyAssignment(sourceKeyCode: 0, action: .openURI(OpenURIAction(uri: address, name: nil)))
        ]
        let opened = expectation(description: "The new URL is opened once")
        opened.assertForOverFulfill = true
        var urls: [URL] = []
        let monitor = try makeMonitor(preferences: preferences) { url in
            urls.append(url)
            opened.fulfill()
            return true
        }
        defer { monitor.stop() }

        XCTAssertNil(monitor.handle(type: .keyDown, event: try event(down: true)))
        let newAddress = "https://example.com/new"
        preferences.keyAssignments[0].action = .openURI(OpenURIAction(uri: newAddress, name: nil))
        XCTAssertNil(monitor.handle(type: .keyUp, event: try event(down: false)))
        try tap(using: monitor)
        await fulfillment(of: [opened], timeout: 1)
        XCTAssertEqual(urls.map(\.absoluteString), [newAddress])
    }

    func testOpenFailureReportsAnErrorAndSuccessfulRetryClearsIt() async throws {
        let preferences = Preferences(defaults: defaults)
        let action = KeyAction.openURI(OpenURIAction(uri: address, name: "Open app"))
        preferences.keyAssignments = [KeyAssignment(sourceKeyCode: 0, action: action)]
        let failed = expectation(description: "The URL handler refused to open")
        let retried = expectation(description: "The next attempt opens the URL")
        var attempts: [URL] = []
        let monitor = try makeMonitor(
            preferences: preferences,
            onError: { error in
                guard case .couldNotOpen? = error as? URIActionError else {
                    return XCTFail("Unexpected error: \(error)")
                }
                failed.fulfill()
            },
            openURI: { url in
                attempts.append(url)
                if attempts.count == 1 { return false }
                retried.fulfill()
                return true
            }
        )
        defer { monitor.stop() }

        try tap(using: monitor)
        await fulfillment(of: [failed], timeout: 1)
        let expectedMessage = L10n.text(
            "error.action", action.displayName, URIActionError.couldNotOpen.localizedDescription
        )
        XCTAssertEqual(preferences.actionError, expectedMessage)
        try tap(using: monitor)
        await fulfillment(of: [retried], timeout: 1)
        XCTAssertEqual(attempts.map(\.absoluteString), [address, address])
        XCTAssertNil(preferences.actionError)
    }

    private func makeMonitor(
        preferences: Preferences,
        onError: @escaping KeyMonitor.ErrorHandler = { XCTFail($0.localizedDescription) },
        openURI: @escaping KeyActionQueue.URIOpener
    ) throws -> KeyMonitor {
        KeyMonitor(
            preferences: preferences, sender: try KeySender(canPostEvents: { false }), openURI: openURI,
            keyboardDeviceManager: KeyboardDeviceManager(), hidKeyRemapper: HIDKeyRemapper { _ in [] },
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }, onError: onError
        )
    }

    private func tap(using monitor: KeyMonitor) throws {
        XCTAssertNil(monitor.handle(type: .keyDown, event: try event(down: true)))
        XCTAssertNil(monitor.handle(type: .keyUp, event: try event(down: false)))
    }

    private func event(down: Bool) throws -> CGEvent {
        try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: down))
    }
}
