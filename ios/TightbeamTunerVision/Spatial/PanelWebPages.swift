import RealityKit
import SwiftUI

/// The web pages one panel of the Immersive Space shows, its chat or its browser page and any
/// pop-up, so they can be taken off it before the panel goes as its window closes.
///
/// SwiftUI takes a panel's views apart a moment after its entity has gone. Until then they are
/// placed on an entity that is nowhere, and asking where one is gives no number. A scroll view
/// asks that as it zooms, and a page that is loading zooms itself to fit, so one still on its
/// panel then stopped the app.
@MainActor
final class PanelWebPages {
    private var takeOff: [() -> Void] = []

    /// `takeOff` takes a page off this panel, if it is still on it.
    func add(takeOff: @escaping () -> Void) {
        self.takeOff.append(takeOff)
    }

    fileprivate func takeAllOff() {
        takeOff.forEach { $0() }
        takeOff = []
    }
}

struct PanelWebPagesComponent: Component {
    let pages: PanelWebPages
}

extension EnvironmentValues {
    /// Nil outside the Immersive Space.
    @Entry var panelWebPages: PanelWebPages?
}

extension Entity {
    /// Takes every web page off this entity's panels. For a window about to leave the space.
    @MainActor
    func takeOffWebPages() {
        components[PanelWebPagesComponent.self]?.pages.takeAllOff()
        children.forEach { $0.takeOffWebPages() }
    }
}
