# Barbar app icon

`Barbar.png` is the original transparent artwork generated with the built-in image-generation tool. `Barbar.icns` contains the macOS icon sizes used by the app bundle and the embedded icon for CLI installations.

Generation prompt:

Use case: logo-brand. Asset type: production macOS application icon for Barbar, a customizable desktop status bar. Create one square 1024x1024 icon, isolated on a genuinely transparent background. A centered dark graphite-indigo rounded-square macOS icon tile with generous smooth continuous corners, occupying about 84% of the canvas, with subtle dimensional ceramic/glass depth. The central symbol is exactly two bold horizontal rounded status-bar capsules stacked with a clear gap: upper capsule soft mint, lower capsule cool periwinkle blue. Each capsule has one small dark circular inset near its left end, suggesting a widget on a status bar. Strong simple silhouette, large forms, carefully balanced spacing, crisp at Dock sizes, understated premium native Mac utility aesthetic, gentle top-left lighting. Straight-on orthographic view. No text, no letters, no gears, no computer mockup, no extra objects, no surrounding scene, no watermark. The alpha outside the rounded tile must be transparent; do not draw a checkerboard. Deliver just the single app icon.

To regenerate the ICNS after replacing the artwork, resize the PNG with `sips` to 16, 32, 64, 128, 256, 512, and 1024 pixels in an iconset, including the matching `@2x` filenames, then run `iconutil -c icns`.
