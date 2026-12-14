import AppKit
import SwiftUI

/// Hosting view that reacts to the first click even when its window isn't key yet.
public final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
