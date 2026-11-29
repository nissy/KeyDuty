import SwiftUI

struct ActionPicker: View {
    @Binding var selection: KeyAction
    let preferences: Preferences
    var isCompact = false
    var allowsNoAction = false
    var allowsModifierDestination = false
    var allowsFnDestination = false
    var accessibilityTitle = L10n.text("common.destination")
    @State private var isPresented = false

    private var name: String {
        switch selection {
        case .none: L10n.text(allowsNoAction ? "common.doNothing" : "action.choose")
        case let .sendKey(code): KeyCatalog.name(for: code)
        case .fnGlobe, .system, .openURI: selection.displayName
        }
    }

    private var label: String {
        guard allowsNoAction, let action = selection.systemAction else { return name }
        switch action {
        case .displayOff: return L10n.text("action.short.displayOff")
        case .lockScreen: return L10n.text("action.short.lock")
        case .sleep: return L10n.text("action.short.sleep")
        case .startScreensaver: return L10n.text("action.short.screensaver")
        case .mediaPlay: return L10n.text("action.short.play")
        case .mediaPause: return L10n.text("action.short.pause")
        }
    }

    var body: some View {
        Button { isPresented = true } label: {
            HStack(spacing: 6) {
                if let action = selection.systemAction {
                    Image(systemName: action.symbol).accessibilityHidden(true)
                } else if selection.uriAction != nil {
                    Image(systemName: "link").accessibilityHidden(true)
                }
                Text(label)
                    .lineLimit(1)
                    .foregroundStyle(selection == .none ? .secondary : .primary)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: isCompact ? 13 : 14))
            .padding(.horizontal, isCompact ? 10 : 12)
            .frame(height: allowsNoAction && isCompact ? 30 : 36)
            .background(Color(nsColor: .quaternaryLabelColor).opacity(0.25), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.1)))
            .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(name)
        .sheet(isPresented: $isPresented) {
            ActionPickerContent(
                title: accessibilityTitle, selection: selection, preferences: preferences,
                allowsNoAction: allowsNoAction, allowsModifierDestination: allowsModifierDestination,
                allowsFnDestination: allowsFnDestination
            ) {
                selection = $0
                isPresented = false
            }
            .interactiveDismissDisabled()
        }
    }
}

private struct ActionPickerContent: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let selection: KeyAction
    let preferences: Preferences
    let allowsNoAction: Bool
    let allowsModifierDestination: Bool
    let allowsFnDestination: Bool
    let onSelect: (KeyAction) -> Void
    @State private var showsActions: Bool
    @State private var showsURIForm: Bool
    @State private var uri: String
    @State private var uriName: String

    init(title: String, selection: KeyAction, preferences: Preferences, allowsNoAction: Bool,
         allowsModifierDestination: Bool, allowsFnDestination: Bool,
         onSelect: @escaping (KeyAction) -> Void) {
        self.title = title
        self.selection = selection
        self.preferences = preferences
        self.allowsNoAction = allowsNoAction
        self.allowsModifierDestination = allowsModifierDestination
        self.allowsFnDestination = allowsFnDestination
        self.onSelect = onSelect
        _showsActions = State(initialValue: selection.usesActionQueue)
        _showsURIForm = State(initialValue: selection.uriAction != nil)
        _uri = State(initialValue: selection.uriAction?.uri ?? "")
        _uriName = State(initialValue: selection.uriAction?.name ?? "")
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding([.horizontal, .top], 16)

            Picker(L10n.text("action.type"), selection: $showsActions) {
                Text(L10n.text("common.key")).tag(false)
                Text(L10n.text("common.action")).tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding([.horizontal, .top], 16)

            if allowsNoAction {
                Button { onSelect(.none) } label: {
                    HStack {
                        Text(L10n.text("common.doNothing"))
                        Spacer()
                        if selection == .none { Image(systemName: "checkmark") }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.top, 12)
                Divider().padding(.horizontal, 16).padding(.top, 10)
            }

            if showsActions {
                if showsURIForm { uriForm } else { actions }
            } else {
                KeyPickerContent(
                    selection: selectedKeyCode, allowsModifiers: false, preferences: preferences,
                    includesOutputModifiers: allowsModifierDestination, includesFunctionKey: allowsFnDestination,
                    showsEmptySelection: !allowsNoAction
                ) { code in
                    onSelect(code.map { keyCode in
                        if allowsFnDestination && keyCode == ModifierKey.function.keyCode { return .fnGlobe }
                        return .sendKey(keyCode: keyCode)
                    } ?? .none)
                }
            }

            Divider()
            HStack {
                Spacer()
                Button(L10n.text("common.cancel"), role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if showsActions && showsURIForm {
                    Button(L10n.text("action.uriApply")) { onSelect(.openURI(draftURI)) }
                        .buttonStyle(.borderedProminent)
                        .disabled(draftURI.url == nil)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
        .frame(width: 360)
    }

    private var selectedKeyCode: CGKeyCode? {
        if case let .sendKey(code) = selection { return code }
        if allowsFnDestination && selection == .fnGlobe { return ModifierKey.function.keyCode }
        return nil
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SystemAction.allCases) { action in
                actionRow(action.displayName, symbol: action.symbol, selected: selection == .system(action)) {
                    onSelect(.system(action))
                }
            }
            actionRow(L10n.text("action.openURI"), symbol: "link", selected: selection.uriAction != nil) {
                showsURIForm = true
            }
            Divider().padding(.vertical, 8)
            Text(L10n.text("action.mediaHelp"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
    }

    private func actionRow(
        _ title: String, symbol: String, selected: Bool, perform: @escaping () -> Void
    ) -> some View {
        Button(action: perform) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 20).accessibilityHidden(true)
                Text(title)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark") }
            }
            .padding(.horizontal, 8)
            .frame(height: 38)
            .contentShape(Rectangle())
            .background(selected ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
    }

    private var draftURI: OpenURIAction {
        let address = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = uriName.trimmingCharacters(in: .whitespacesAndNewlines)
        return OpenURIAction(uri: address, name: title.isEmpty ? nil : title)
    }

    private var uriForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { showsURIForm = false } label: {
                Label(L10n.text("action.list"), systemImage: "chevron.left")
            }
            .buttonStyle(.plain)
            TextField(L10n.text("action.uri"), text: $uri)
            TextField(L10n.text("action.uriName"), text: $uriName)
            if !draftURI.uri.isEmpty && draftURI.url == nil {
                Text(L10n.text("error.invalidURI"))
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .textFieldStyle(.roundedBorder)
        .padding(16)
    }
}
