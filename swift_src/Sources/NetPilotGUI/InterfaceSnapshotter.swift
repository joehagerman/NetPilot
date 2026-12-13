import AppKit

public struct InterfaceCaptureResult: Sendable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let byteCount: Int
    public let includedTitlebar: Bool
}

@MainActor
public enum InterfaceSnapshotter {
    public static func copyMainWindowToPasteboard() -> InterfaceCaptureResult? {
        guard let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.isVisible })
            ?? NSApp.windows.first(where: { !($0 is NSPanel) }),
              let contentView = window.contentView else {
            return nil
        }

        contentView.layoutSubtreeIfNeeded()
        let scale = max(1.0, window.backingScaleFactor)

        // 1. Capture titlebar + toolbar header strip if available
        var titlebarRep: NSBitmapImageRep? = nil
        var titlebarHeight: CGFloat = 0
        if let themeFrame = contentView.superview {
            let th = max(0, themeFrame.bounds.height - window.contentLayoutRect.height)
            if th > 0, themeFrame.bounds.width > 0 {
                let titleRect = NSRect(
                    x: 0,
                    y: themeFrame.bounds.height - th,
                    width: themeFrame.bounds.width,
                    height: th
                )
                if let rep = themeFrame.bitmapImageRepForCachingDisplay(in: titleRect) {
                    themeFrame.cacheDisplay(in: titleRect, to: rep)
                    titlebarRep = rep
                    titlebarHeight = th
                }
            }
        }

        // 2. Capture full unclipped scrollable body (or fallback to contentView)
        var bodyRep: NSBitmapImageRep? = nil
        var bodySize = NSSize.zero
        let maxHeight: CGFloat = 12_000

        var pinnedHeaderRep: NSBitmapImageRep?
        var pinnedHeaderHeight: CGFloat = 0

        if let scrollView = findLargestScrollView(in: contentView),
           let docView = scrollView.documentView,
           docView.bounds.width > 0,
           docView.bounds.height > 0 {
            let svInContent = scrollView.convert(scrollView.bounds, to: contentView)
            let topOfScroll = svInContent.maxY
            let pinnedH = max(0, contentView.bounds.height - topOfScroll)
            if pinnedH > 1 {
                let pinnedRect = NSRect(x: 0, y: topOfScroll, width: contentView.bounds.width, height: pinnedH)
                if let pRep = contentView.bitmapImageRepForCachingDisplay(in: pinnedRect) {
                    contentView.cacheDisplay(in: pinnedRect, to: pRep)
                    pinnedHeaderRep = pRep
                    pinnedHeaderHeight = pinnedH
                }
            }

            let savedOrigin = scrollView.contentView.bounds.origin
            let clampedHeight = min(docView.bounds.height, maxHeight)
            let captureRect = NSRect(x: 0, y: 0, width: docView.bounds.width, height: clampedHeight)
            if let rep = docView.bitmapImageRepForCachingDisplay(in: captureRect) {
                docView.cacheDisplay(in: captureRect, to: rep)
                bodyRep = rep
                bodySize = captureRect.size
            }
            if scrollView.contentView.bounds.origin != savedOrigin {
                scrollView.contentView.setBoundsOrigin(savedOrigin)
            }
        }

        if bodyRep == nil, contentView.bounds.width > 0, contentView.bounds.height > 0 {
            let captureRect = contentView.bounds
            if let rep = contentView.bitmapImageRepForCachingDisplay(in: captureRect) {
                contentView.cacheDisplay(in: captureRect, to: rep)
                bodyRep = rep
                bodySize = captureRect.size
            }
        }

        guard let finalBodyRep = bodyRep, bodySize.width > 0, bodySize.height > 0 else {
            return nil
        }

        // 3. Composite onto opaque Retina bitmap matching window's effectiveAppearance
        let totalWidth = max(bodySize.width, max(titlebarRep?.size.width ?? 0, pinnedHeaderRep?.size.width ?? 0))
        let totalHeight = titlebarHeight + pinnedHeaderHeight + bodySize.height
        let pixelWidth = max(1, Int((totalWidth * scale).rounded()))
        let pixelHeight = max(1, Int((totalHeight * scale).rounded()))

        guard let compositeRep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        compositeRep.size = NSSize(width: totalWidth, height: totalHeight)

        guard let ctx = NSGraphicsContext(bitmapImageRep: compositeRep) else {
            return nil
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            NSRect(x: 0, y: 0, width: totalWidth, height: totalHeight).fill()

            if let titleRep = titlebarRep, titlebarHeight > 0 {
                let titleDrawRect = NSRect(x: 0, y: bodySize.height + pinnedHeaderHeight, width: totalWidth, height: titlebarHeight)
                titleRep.draw(in: titleDrawRect)
            }
            if let pRep = pinnedHeaderRep, pinnedHeaderHeight > 0 {
                let pinnedDrawRect = NSRect(x: 0, y: bodySize.height, width: totalWidth, height: pinnedHeaderHeight)
                pRep.draw(in: pinnedDrawRect)
            }
            let bodyDrawRect = NSRect(x: 0, y: 0, width: bodySize.width, height: bodySize.height)
            finalBodyRep.draw(in: bodyDrawRect)
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let pngData = compositeRep.representation(using: .png, properties: [:]) else {
            return nil
        }

        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        if let tiffData = compositeRep.tiffRepresentation {
            item.setData(tiffData, forType: .tiff)
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.writeObjects([item]) else {
            return nil
        }

        return InterfaceCaptureResult(
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            byteCount: pngData.count,
            includedTitlebar: titlebarRep != nil
        )
    }

    private static func findLargestScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView? = nil
        var bestArea: CGFloat = 0

        func walk(_ v: NSView) {
            if let sv = v as? NSScrollView, let doc = sv.documentView, doc.bounds.width > 0, doc.bounds.height > 0 {
                let area = doc.bounds.width * doc.bounds.height
                if area > bestArea {
                    best = sv
                    bestArea = area
                }
            }
            for sub in v.subviews {
                walk(sub)
            }
        }
        walk(view)
        return best
    }
}
