import SwiftUI

/// Share, just outside a chat or browser window's top right corner, offered only while a SharePlay
/// session can take a shared window. While the window is shared it stays lit, and stops sharing it.
struct WindowShareButton: View {
    /// How far the button's center is from the window's corner, in meters, each way.
    static let cornerGap: Float = 0.026
    let sharing: WindowSharing
    let key: String
    let action: () -> Void

    private func testName(_ isShared: Bool) -> String {
        "\(isShared ? "Stop Sharing Window" : "Share Window") \(key)"
    }

    var body: some View {
        if sharing.canShare {
            let isShared = sharing.isShared(key)
            let label = isShared ? "Stop Sharing Window" : "Share Window"
            Button(action: action) {
                Image(systemName: "shareplay")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isShared ? .black : .white)
                    .frame(width: 44, height: 44)
                    .background(isShared ? AnyShapeStyle(.green) : AnyShapeStyle(.regularMaterial), in: .circle)
            }
            .buttonStyle(.plain)
            .buttonBorderShape(.circle)
            .contentShape(.circle)
            .hoverEffect(.lift)
            .accessibilityLabel(label)
            #if DEBUG
            // A UI test presses Share or Stop Sharing by name, whichever the button is now.
            .onChange(of: isShared, initial: true) { wasShared, isShared in
                UITestControls.actions[testName(wasShared)] = nil
                UITestControls.actions[testName(isShared)] = action
            }
            .onDisappear {
                UITestControls.actions[testName(false)] = nil
                UITestControls.actions[testName(true)] = nil
            }
            #endif
        }
    }
}
