import CoreGraphics

enum GalleryLayout {
    static let minimumViewportHeight: CGFloat = 180

    /// A gallery scroll view must always receive a finite viewport.  Its
    /// contents are allowed to grow; its viewport is not.
    static func viewportHeight(availableHeight: CGFloat) -> CGFloat {
        guard availableHeight.isFinite else { return minimumViewportHeight }
        return max(minimumViewportHeight, availableHeight)
    }
}
