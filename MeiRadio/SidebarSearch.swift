import AppKit
import SwiftUI

extension View {
    /// The search field above the station list, and what ⌘F focuses.
    @ViewBuilder
    func sidebarSearch() -> some View {
        if #available(macOS 27.0, *), !SidebarSearch.forcesOwnField {
            modifier(NativeSidebarSearch())
        } else {
            // On older systems a `.searchable` field in the sidebar doesn't show up above a
            // ScrollView (it does above a List), so the field is our own.
            VStack(spacing: 0) {
                SidebarSearchField()
                    .padding(.horizontal, 10)
                    .padding(.top, 4)
                    .padding(.bottom, 8)
                self
            }
        }
    }
}

private enum SidebarSearch {
    static let prompt = String(localized: "Search channels")

    /// Debug builds only: `-ownSearchField YES` shows our own field on every system.
    static var forcesOwnField: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "ownSearchField")
        #else
        false
        #endif
    }
}

@available(macOS 27.0, *)
private struct NativeSidebarSearch: ViewModifier {
    @EnvironmentObject private var store: RadioStore
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .searchable(text: $store.searchText, placement: .sidebar, prompt: Text(verbatim: SidebarSearch.prompt))
            .searchFocused($isFocused)
            .onChange(of: store.wantsSearchFocus, initial: true) {
                guard store.wantsSearchFocus else { return }
                isFocused = true
                store.wantsSearchFocus = false
            }
    }
}

/// AppKit's own search field, which is what `.searchable` shows too: magnifier, prompt and
/// clear button come with it.
private struct SidebarSearchField: NSViewRepresentable {
    @EnvironmentObject private var store: RadioStore

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = Field()
        field.placeholderString = SidebarSearch.prompt
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        // The clear button sends the action.
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        field.sendsSearchStringImmediately = true
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        if field.stringValue != store.searchText { field.stringValue = store.searchText }
        guard store.wantsSearchFocus else { return }
        // The field has no window yet when it was just made.
        DispatchQueue.main.async { [store] in
            store.wantsSearchFocus = false
            field.window?.makeFirstResponder(field)
        }
    }

    /// Never takes the keyboard by itself when the window opens: there the space bar and the
    /// arrow keys belong to the station list.
    private final class Field: NSSearchField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refusesFirstResponder = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.refusesFirstResponder = false }
        }

        override func mouseDown(with event: NSEvent) {
            refusesFirstResponder = false
            super.mouseDown(with: event)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        private let store: RadioStore

        init(store: RadioStore) { self.store = store }

        @objc func changed(_ field: NSSearchField) {
            if store.searchText != field.stringValue { store.searchText = field.stringValue }
        }

        func controlTextDidChange(_ notification: Notification) {
            (notification.object as? NSSearchField).map(changed)
        }

        /// Esc clears the field; in an empty field it leaves it.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            if control.stringValue.isEmpty {
                control.window?.makeFirstResponder(nil)
            } else {
                control.stringValue = ""
                store.searchText = ""
            }
            return true
        }
    }
}
