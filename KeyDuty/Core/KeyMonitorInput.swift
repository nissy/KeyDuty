@preconcurrency import CoreGraphics

extension KeyMonitor {
    func handleInput(type: CGEventType, event: CGEvent) -> CGEvent? {
        if type == SystemKeyInput.eventType {
            stateMachine.cancel()
            return remapKeyEvent(event)
        }

        switch type {
        case .flagsChanged:
            return handleFlagsChanged(event)
        case .keyDown:
            stateMachine.cancel()
            return remapKeyEvent(event)
        case .keyUp:
            return remapKeyEvent(event)
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel:
            stateMachine.cancel()
        default:
            break
        }

        return modifierRemapper.applyingFlags(to: event)
    }

    private func remapKeyEvent(_ event: CGEvent) -> CGEvent? {
        do {
            let origin = keyboardDeviceManager.origin(for: event)
            let input = try SystemKeyInput.normalizedEvent(event) ?? event
            let source = CGKeyCode(exactly: input.getIntegerValueField(.keyboardEventKeycode))
            if origin.senderID == 0, input.type == .keyUp, let source,
               keyRemapper.hasKnownPress(source) {
                // 送信元が欠けた解放を別キーボードへ推測で結び付けず、未解放状態を取り消す。
                resetState(preservingOriginalKeys: false)
            }
            let flags = modifierRemapper.flags(for: event.flags)
            let result = try keyRemapper.remap(
                input, assignments: preferences.assignments(for: origin.keyboardID), origin: origin,
                modifiers: functionKeyState.modifiers(for: flags)
            )
            if let modifier = result.heldModifier, let source {
                return modifierRemapper.handleKey(input, source: source, senderID: origin.senderID,
                                                  destination: modifier)
            }
            if let action = result.action {
                let actionInput = source.flatMap { source in
                    result.isPressRelease ? KeyActionQueue.Input(senderID: origin.senderID, keyCode: source) : nil
                }
                try actionQueue.perform(action, triggeringEvent: event, input: actionInput)
            }
            let output = result.event === input ? event : result.event
            if let output, output.flags != flags { output.flags = flags }
            return output
        } catch {
            releaseRemappedKeys()
            onError(error)
            return event
        }
    }

    private func handleFlagsChanged(_ event: CGEvent) -> CGEvent? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard let key = ModifierKey.from(keyCode: keyCode) else {
            stateMachine.cancel()
            return modifierRemapper.applyingFlags(to: event)
        }

        if startupSuppressedMasks.contains(key.flagMask) {
            if !event.flags.contains(key.flagMask) {
                startupSuppressedMasks.remove(key.flagMask)
            }
            functionKeyState.update(event)
            return modifierRemapper.applyingFlags(to: event)
        }

        let origin = keyboardDeviceManager.origin(for: event)
        if origin.senderID == 0, stateMachine.hasKnownPress(key) || modifierRemapper.hasKnownPress(key) {
            resetState(preservingOriginalKeys: false)
            return event
        }
        let assignments = preferences.assignments(for: origin.keyboardID).filter {
            $0.separatesPressAndRelease || $0.action != .fnGlobe
        }
        let destination = assignments.first {
            !$0.separatesPressAndRelease && $0.modifierKey == key
        }?.action.heldModifier
        let physical = modifierRemapper.handlePhysical(
            event, key: key, senderID: origin.senderID, destination: destination
        )
        if case let .remapped(output) = physical {
            stateMachine.cancel()
            return output
        }
        functionKeyState.update(event)
        let result = stateMachine.handle(
            key, flags: event.flags, origin: origin, assignments: assignments
        )
        for action in result.actions {
            do {
                let actionInput = result.isPressRelease
                    ? KeyActionQueue.Input(senderID: origin.senderID, keyCode: key.keyCode) : nil
                try actionQueue.perform(action, triggeringEvent: event, input: actionInput)
            } catch {
                Logger.keyMonitor.error("Failed to send action: \(error.localizedDescription, privacy: .public)")
                onError(error)
            }
        }
        if case .alreadyHeld = physical { return nil }
        return result.suppressEvent ? nil : modifierRemapper.applyingFlags(to: event)
    }
}
