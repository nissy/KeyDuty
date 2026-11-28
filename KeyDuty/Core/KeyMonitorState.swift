import AppKit
import CoreGraphics
import Darwin
import Foundation

struct MonitorSuspensionState {
    enum Reason: Hashable {
        case systemSleep
        case screenLock
        case secureInput
    }

    private(set) var activeReasons: Set<Reason> = []

    var isSuspended: Bool { !activeReasons.isEmpty }

    @discardableResult
    mutating func set(_ reason: Reason, active: Bool) -> Bool {
        if active { return activeReasons.insert(reason).inserted }
        return activeReasons.remove(reason) != nil
    }
}

struct KeyInputTiming {
    struct Sample {
        let eventTimestamp: CGEventTimestamp
        let startedAt: UInt64
    }

    private(set) var sampleCount = 0
    private(set) var maxEventToStartNanoseconds: UInt64?
    private(set) var maxProcessingNanoseconds: UInt64 = 0

    static func start(type: CGEventType, event: CGEvent) -> Sample? {
        guard type == .keyDown || type == .keyUp || type == .flagsChanged || type == SystemKeyInput.eventType
        else { return nil }
        let startedAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        return Sample(eventTimestamp: event.timestamp, startedAt: startedAt)
    }

    mutating func record(_ sample: Sample, finishedAt: UInt64 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) {
        sampleCount += 1
        maxProcessingNanoseconds = max(maxProcessingNanoseconds, finishedAt - sample.startedAt)

        // 合成したイベントなど、時刻が使えない場合も処理時間は集計する。
        guard sample.eventTimestamp != 0, sample.eventTimestamp <= sample.startedAt else { return }
        let eventToStart = sample.startedAt - sample.eventTimestamp
        maxEventToStartNanoseconds = max(maxEventToStartNanoseconds ?? 0, eventToStart)
    }

    mutating func logSummary() {
        let count = sampleCount
        guard count > 0 else { return }
        let maxEventToStartUs = maxEventToStartNanoseconds.map { String($0 / 1_000) } ?? "unavailable"
        let maxProcessingUs = maxProcessingNanoseconds / 1_000
        Logger.inputTiming.notice(
            """
            Keyboard input timing samples=\(count, privacy: .public) \
            eventToStartMaxUs=\(maxEventToStartUs, privacy: .public) \
            processingMaxUs=\(maxProcessingUs, privacy: .public)
            """
        )
        self = Self()
    }
}

enum KeyMonitorError: LocalizedError {
    case eventTapCreationFailed
    case listenAccessDenied
    case capsLockRemappingFailed

    var errorDescription: String? {
        switch self {
        case .eventTapCreationFailed:
            L10n.text("error.monitor")
        case .listenAccessDenied:
            L10n.text("error.listenRevoked")
        case .capsLockRemappingFailed:
            L10n.text("error.capsLockRemapping")
        }
    }
}

extension KeyMonitor {
    func registerLifecycleObservers() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceCenter.addObserver(
            self, selector: #selector(suspendForSystemSleep), name: NSWorkspace.willSleepNotification, object: nil
        )
        workspaceCenter.addObserver(
            self, selector: #selector(resumeFromSystemSleep), name: NSWorkspace.didWakeNotification, object: nil
        )

        let distributedCenter = DistributedNotificationCenter.default()
        distributedCenter.addObserver(
            self, selector: #selector(suspendForScreenLock), name: Notification.Name("com.apple.screenIsLocked"),
            object: nil
        )
        distributedCenter.addObserver(
            self, selector: #selector(resumeFromScreenLock), name: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil
        )
    }

    @objc
    private func suspendForSystemSleep() {
        updateSuspensionReason(.systemSleep, active: true)
    }

    @objc
    private func resumeFromSystemSleep() {
        updateSuspensionReason(.systemSleep, active: false)
    }

    @objc
    private func suspendForScreenLock() {
        updateSuspensionReason(.screenLock, active: true)
    }

    @objc
    private func resumeFromScreenLock() {
        updateSuspensionReason(.screenLock, active: false)
    }
}
