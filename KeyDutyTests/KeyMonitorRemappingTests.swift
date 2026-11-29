import CoreGraphics
import IOKit.hidsystem
import XCTest
@testable import KeyDuty

private final class RecordingEventPoster: KeyEventPosting {
    var requests: [KeyEventRequest] = []

    func post(_ request: KeyEventRequest, source: CGEventSource) throws {
        requests.append(request)
    }
}

@MainActor
final class KeyMonitorRemappingTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() async throws {
        suiteName = "KeyMonitorRemappingTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func event(_ keyCode: CGKeyCode, type: CGEventType, flags: CGEventFlags = []) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: keyCode, keyDown: type != .keyUp))
        event.type = type
        event.flags = flags
        return event
    }

    func testNormalRemappingCancelsModifierTapAndPreservesShortcut() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments += [KeyAssignment(sourceKeyCode: 0, destinationKeyCode: 11)]
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, canPostEvents: { true })
        let monitor = KeyMonitor(
            preferences: preferences, sender: sender,
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )

        let commandDown = try event(55, type: .flagsChanged, flags: .maskCommand)
        let keyDown = try event(0, type: .keyDown, flags: .maskCommand)
        let keyUp = try event(0, type: .keyUp, flags: .maskCommand)
        let commandUp = try event(55, type: .flagsChanged)
        _ = monitor.handle(type: .flagsChanged, event: commandDown)
        let remappedDown = try XCTUnwrap(monitor.handle(type: .keyDown, event: keyDown))
        let remappedUp = try XCTUnwrap(monitor.handle(type: .keyUp, event: keyUp))
        _ = monitor.handle(type: .flagsChanged, event: commandUp)

        XCTAssertEqual(remappedDown.getIntegerValueField(.keyboardEventKeycode), 11)
        XCTAssertEqual(remappedUp.getIntegerValueField(.keyboardEventKeycode), 11)
        XCTAssertEqual(remappedDown.flags, .maskCommand)
        XCTAssertTrue(poster.requests.isEmpty)
    }

    func testModifierTapStillSendsOriginalActionAndOwnEventsBypassRemapping() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments += [KeyAssignment(sourceKeyCode: 102, destinationKeyCode: 11)]
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, sessionToken: 123, canPostEvents: { true })
        let monitor = KeyMonitor(
            preferences: preferences, sender: sender,
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )
        for event in [
            try event(55, type: .flagsChanged, flags: .maskCommand),
            try event(55, type: .flagsChanged)
        ] {
            _ = monitor.handle(type: event.type, event: event)
        }

        XCTAssertEqual(poster.requests.map(\.keyCode), [102, 102])
        XCTAssertEqual(poster.requests.map(\.isKeyDown), [true, false])
        let ownEvent = try event(102, type: .keyDown)
        ownEvent.setIntegerValueField(.eventSourceUserData, value: sender.sessionToken)
        let output = try XCTUnwrap(monitor.handle(type: .keyDown, event: ownEvent))
        XCTAssertEqual(output.getIntegerValueField(.keyboardEventKeycode), 102)
    }

    func testResetAndStopReleaseHeldDestinationOnlyOnce() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments += [KeyAssignment(sourceKeyCode: 0, destinationKeyCode: 11)]
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, sessionToken: 123, canPostEvents: { true })
        let monitor = KeyMonitor(
            preferences: preferences, sender: sender,
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )
        _ = monitor.handle(type: .keyDown, event: try event(0, type: .keyDown))

        monitor.resetState()
        monitor.stop()

        XCTAssertEqual(poster.requests, [
            KeyEventRequest(keyCode: 11, isKeyDown: false, userData: 123, preservesModifiers: true)
        ])
    }

    func testTapTimeoutReleasesHeldDestinationOnlyOnce() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments += [KeyAssignment(sourceKeyCode: 0, destinationKeyCode: 11)]
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, sessionToken: 123, canPostEvents: { true })
        let monitor = KeyMonitor(
            preferences: preferences, sender: sender,
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )
        _ = monitor.handle(type: .keyDown, event: try event(0, type: .keyDown))

        let timeout = try event(0, type: .tapDisabledByTimeout)
        XCTAssertTrue(monitor.handle(type: .tapDisabledByTimeout, event: timeout) === timeout)
        monitor.stop()

        XCTAssertEqual(poster.requests, [
            KeyEventRequest(keyCode: 11, isKeyDown: false, userData: 123, preservesModifiers: true)
        ])
    }

    func testRecordingBypassesBothBehaviorsAndResumesAfterRecording() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments.append(KeyAssignment(sourceKeyCode: 0, destinationKeyCode: 11))
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, canPostEvents: { true })
        let monitor = KeyMonitor(
            preferences: preferences, sender: sender,
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )
        preferences.isRecordingKey = true
        let original = try event(0, type: .keyDown)
        XCTAssertTrue(monitor.handle(type: .keyDown, event: original) === original)
        for event in [
            try event(55, type: .flagsChanged, flags: .maskCommand),
            try event(55, type: .flagsChanged)
        ] {
            _ = monitor.handle(type: event.type, event: event)
        }
        XCTAssertTrue(poster.requests.isEmpty)

        preferences.isRecordingKey = false
        for event in [
            try event(55, type: .flagsChanged, flags: .maskCommand),
            try event(55, type: .flagsChanged)
        ] {
            _ = monitor.handle(type: event.type, event: event)
        }
        XCTAssertEqual(poster.requests.map(\.keyCode), [102, 102])
        let output = try XCTUnwrap(monitor.handle(type: .keyDown, event: try event(0, type: .keyDown)))
        XCTAssertEqual(output.getIntegerValueField(.keyboardEventKeycode), 11)
    }

    func testStartingRecordingReleasesHeldRemappingImmediately() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments.append(KeyAssignment(sourceKeyCode: 0, destinationKeyCode: 11))
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, canPostEvents: { true })
        let monitor = KeyMonitor(
            preferences: preferences, sender: sender,
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )
        _ = monitor.handle(type: .keyDown, event: try event(0, type: .keyDown))

        preferences.isRecordingKey = true
        XCTAssertEqual(poster.requests.count, 1)
        XCTAssertEqual(poster.requests.first?.keyCode, 11)
        XCTAssertEqual(poster.requests.first?.isKeyDown, false)
        XCTAssertFalse(Preferences(defaults: defaults).isRecordingKey)
    }

    func testDisablingModifierWhileHeldDoesNotSendActionOnRelease() throws {
        let preferences = Preferences(defaults: defaults)
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, canPostEvents: { true })
        let monitor = KeyMonitor(
            preferences: preferences, sender: sender,
            isSecureInputEnabled: { false }, currentModifierFlags: { [] }
        )
        _ = monitor.handle(type: .flagsChanged, event: try event(55, type: .flagsChanged, flags: .maskCommand))
        preferences.setEnabled(false, for: .leftCommand)
        _ = monitor.handle(type: .flagsChanged, event: try event(55, type: .flagsChanged))
        XCTAssertTrue(poster.requests.isEmpty)
    }

    func testOrdinaryKeyHoldsModifierForTypingAndMouseEvents() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments = [KeyAssignment(sourceKeyCode: 0, destinationKeyCode: 56)]
        let monitor = KeyMonitor(preferences: preferences, sender: try KeySender(),
                                 isSecureInputEnabled: { false }, currentModifierFlags: { [] })
        let down = try XCTUnwrap(monitor.handle(type: .keyDown, event: event(0, type: .keyDown)))
        XCTAssertEqual(down.type, .flagsChanged)
        XCTAssertEqual(down.getIntegerValueField(.keyboardEventKeycode), 56)
        XCTAssertTrue(down.flags.contains(.maskShift))

        let repeatKey = try event(0, type: .keyDown)
        repeatKey.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertNil(monitor.handle(type: .keyDown, event: repeatKey))
        for type: CGEventType in [.keyDown, .keyUp, .leftMouseDown, .leftMouseDragged] {
            let input = try event(8, type: type)
            XCTAssertTrue(monitor.handle(type: type, event: input)?.flags.contains(.maskShift) == true)
        }

        preferences.keyAssignments.removeAll()
        let up = try XCTUnwrap(monitor.handle(type: .keyUp, event: event(0, type: .keyUp)))
        XCTAssertEqual(up.type, .flagsChanged)
        XCTAssertEqual(up.getIntegerValueField(.keyboardEventKeycode), 56)
        XCTAssertFalse(up.flags.contains(.maskShift))
        XCTAssertEqual(monitor.handle(type: .keyDown, event: try event(8, type: .keyDown))?.flags, [])
    }

    func testModifierSourceIsReplacedAndPhysicalShiftRemainsHeld() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments = [KeyAssignment(sourceKeyCode: 62, destinationKeyCode: 60)]
        let monitor = KeyMonitor(preferences: preferences, sender: try KeySender(),
                                 isSecureInputEnabled: { false }, currentModifierFlags: { [] })
        let controlDown = try event(62, type: .flagsChanged, flags: .maskControl)
        let rightShift = try XCTUnwrap(monitor.handle(type: .flagsChanged, event: controlDown))
        XCTAssertEqual(rightShift.getIntegerValueField(.keyboardEventKeycode), 60)
        XCTAssertTrue(rightShift.flags.contains(.maskShift))
        XCTAssertFalse(rightShift.flags.contains(.maskControl))

        let leftShiftDown = try event(56, type: .flagsChanged, flags: [.maskShift, .maskControl])
        XCTAssertEqual(monitor.handle(type: .flagsChanged, event: leftShiftDown)?.flags.contains(.maskControl), false)
        let controlUp = try event(62, type: .flagsChanged, flags: .maskShift)
        let rightShiftUp = try XCTUnwrap(monitor.handle(type: .flagsChanged, event: controlUp))
        XCTAssertEqual(rightShiftUp.getIntegerValueField(.keyboardEventKeycode), 60)
        XCTAssertTrue(rightShiftUp.flags.contains(.maskShift))
        let leftShiftUp = try event(56, type: .flagsChanged)
        XCTAssertEqual(monitor.handle(type: .flagsChanged, event: leftShiftUp)?.flags, [])
    }

    func testSharedModifierStaysHeldUntilLastSourceReleasesOrMonitoringResets() throws {
        let preferences = Preferences(defaults: defaults)
        preferences.keyAssignments = [
            KeyAssignment(sourceKeyCode: 0, destinationKeyCode: 55),
            KeyAssignment(sourceKeyCode: 11, destinationKeyCode: 55)
        ]
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, sessionToken: 123, canPostEvents: { true })
        let monitor = KeyMonitor(preferences: preferences, sender: sender,
                                 isSecureInputEnabled: { false }, currentModifierFlags: { .maskAlternate })
        XCTAssertNotNil(monitor.handle(type: .keyDown, event: try event(0, type: .keyDown)))
        XCTAssertNil(monitor.handle(type: .keyDown, event: try event(11, type: .keyDown)))
        XCTAssertNil(monitor.handle(type: .keyUp, event: try event(0, type: .keyUp)))
        XCTAssertTrue(monitor.handle(type: .keyDown, event: try event(8, type: .keyDown))?
            .flags.contains(.maskCommand) == true)
        monitor.resetState()
        monitor.stop()
        XCTAssertEqual(poster.requests, [
            KeyEventRequest(keyCode: 55, isKeyDown: false, userData: 123, modifierFlags: .maskAlternate)
        ])
    }

    func testPhysicalAndRemappedRightShiftStayHeldUntilBothAreReleased() throws {
        let preferences = Preferences(defaults: defaults)
        let rightShift = ModifierKey.rightShift.keyCode
        preferences.keyAssignments = [KeyAssignment(sourceKeyCode: 0, destinationKeyCode: rightShift)]
        let rightShiftFlags = CGEventFlags.maskShift.union(CGEventFlags(rawValue: UInt64(NX_DEVICERSHIFTKEYMASK)))

        for physicalReleasesFirst in [true, false] {
            let monitor = KeyMonitor(
                preferences: preferences, sender: try KeySender(canPostEvents: { false }),
                keyboardDeviceManager: KeyboardDeviceManager(), hidKeyRemapper: HIDKeyRemapper { _ in [] },
                isSecureInputEnabled: { false }, currentModifierFlags: { [] }
            )
            defer { monitor.stop() }
            let mappedDown = try XCTUnwrap(monitor.handle(type: .keyDown, event: event(0, type: .keyDown)))
            XCTAssertEqual(mappedDown.type, .flagsChanged)
            XCTAssertEqual(mappedDown.flags, rightShiftFlags)
            let physicalDown = try event(rightShift, type: .flagsChanged, flags: rightShiftFlags)
            XCTAssertNil(monitor.handle(type: .flagsChanged, event: physicalDown))

            let physicalUp = try event(rightShift, type: .flagsChanged)
            let mappedUp = try event(0, type: .keyUp, flags: physicalReleasesFirst ? [] : rightShiftFlags)
            let firstUp = physicalReleasesFirst ? physicalUp : mappedUp
            let lastUp = physicalReleasesFirst ? mappedUp : physicalUp
            XCTAssertNil(monitor.handle(type: firstUp.type, event: firstUp))
            let letter = try event(8, type: .keyDown, flags: physicalReleasesFirst ? [] : rightShiftFlags)
            XCTAssertEqual(monitor.handle(type: .keyDown, event: letter)?.flags, rightShiftFlags)
            let finalShift = try XCTUnwrap(monitor.handle(type: lastUp.type, event: lastUp))
            XCTAssertEqual(finalShift.type, .flagsChanged)
            XCTAssertEqual(finalShift.getIntegerValueField(.keyboardEventKeycode), Int64(rightShift))
            XCTAssertEqual(finalShift.flags, [])
            XCTAssertEqual(monitor.handle(type: .keyUp, event: try event(8, type: .keyUp))?.flags, [])
        }
    }

    func testSplitModifierUsesItsConfiguredActionsEvenWithASavedHeldRemapping() throws {
        let preferences = Preferences(defaults: defaults)
        var assignment = KeyAssignment(sourceKeyCode: 62, destinationKeyCode: 56)
        assignment.setSeparatesPressAndRelease(true)
        assignment.pressReleaseActions.onPress = .f13
        preferences.keyAssignments = [assignment]
        let poster = RecordingEventPoster()
        let sender = try KeySender(poster: poster, canPostEvents: { true })
        let monitor = KeyMonitor(preferences: preferences, sender: sender,
                                 isSecureInputEnabled: { false }, currentModifierFlags: { [] })

        let control = try event(62, type: .flagsChanged, flags: .maskControl)
        XCTAssertTrue(monitor.handle(type: .flagsChanged, event: control) === control)
        XCTAssertEqual(control.flags, .maskControl)
        _ = monitor.handle(type: .flagsChanged, event: try event(62, type: .flagsChanged))
        XCTAssertEqual(poster.requests.map(\.keyCode), [105, 105])
    }
}
