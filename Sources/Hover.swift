import AppKit
import SwiftUI

private struct ActionHover: ViewModifier {
  @Environment(\.isEnabled) private var enabled
  @State private var over = false

  func body(content: Content) -> some View {
    pointer(content)
      .brightness(enabled && over ? 0.075 : 0)
      .onContinuousHover { phase in
        switch phase {
        case .active where enabled:
          if !over { over = true }
          // Native controls can reset the cursor as the pointer moves.
          if NSCursor.current != .pointingHand { NSCursor.pointingHand.set() }
        default: leave()
        }
      }
      .onChange(of: enabled) { active in if !active { leave() } }
      .onDisappear { leave() }
  }

  @ViewBuilder
  private func pointer(_ content: Content) -> some View {
    if #available(macOS 15, *) {
      content.pointerStyle(enabled ? .link : nil)
    } else {
      content
    }
  }

  private func leave() {
    guard over else { return }
    over = false
    if NSCursor.current == .pointingHand { NSCursor.arrow.set() }
  }
}

extension View {
  func actionCursor() -> some View { modifier(ActionHover()) }
}
