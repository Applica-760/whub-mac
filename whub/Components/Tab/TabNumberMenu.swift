import SwiftUI

struct TabNumberMenu<ID: Hashable>: View {
    let ids: [ID]
    let isActive: Bool
    let isShortcutTarget: () -> Bool
    let title: (Int) -> String
    let select: (ID) -> Void

    var body: some View {
        ForEach(1...9, id: \.self) { number in
            Button(title(number)) {
                guard isActive, isShortcutTarget(), ids.indices.contains(number - 1) else { return }
                select(ids[number - 1])
            }
            .keyboardShortcut(KeyEquivalent(Character(String(number))), modifiers: .command)
            .disabled(!isActive || !ids.indices.contains(number - 1))
        }
    }
}
