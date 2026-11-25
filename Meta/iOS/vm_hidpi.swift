// Run inside the Monterey guest after changing its Tart display preset.
import CoreGraphics
import Foundation

let display = CGMainDisplayID()
let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
guard let current = CGDisplayCopyDisplayMode(display),
      let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode],
      let retina = modes.first(where: {
          $0.pixelWidth == current.pixelWidth && $0.pixelHeight == current.pixelHeight
              && $0.pixelWidth == 2 * $0.width && $0.pixelHeight == 2 * $0.height
      }) else {
    fputs("The current display has no matching 2x HiDPI mode.\n", stderr)
    exit(1)
}

if current.ioDisplayModeID != retina.ioDisplayModeID {
    var configuration: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&configuration) == .success, let config = configuration else {
        fputs("Cannot begin display configuration.\n", stderr)
        exit(1)
    }
    guard CGConfigureDisplayWithDisplayMode(config, display, retina, nil) == .success else {
        CGCancelDisplayConfiguration(config)
        fputs("Cannot select HiDPI mode.\n", stderr)
        exit(1)
    }
    guard CGCompleteDisplayConfiguration(config, .permanently) == .success else {
        fputs("Cannot save HiDPI mode.\n", stderr)
        exit(1)
    }
}
guard let active = CGDisplayCopyDisplayMode(display),
      active.width == retina.width && active.height == retina.height else {
    fputs("Monterey did not activate the requested display mode.\n", stderr)
    exit(1)
}
print("Desktop: \(active.width)x\(active.height) points, \(active.pixelWidth)x\(active.pixelHeight) pixels")
