#!/bin/bash
set -euo pipefail

APP_NAME="Fanny"
BUNDLE_DIR="Fanny.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
SDK_PATH=$(xcrun --show-sdk-path)

echo "Building $APP_NAME.app..."
rm -rf "$BUNDLE_DIR"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# Compile release binaries
swiftc -O -target arm64-apple-macosx14.0 -sdk "$SDK_PATH" \
  -framework IOKit \
  Sources/FannySMC/main.swift -o "$MACOS_DIR/fanny-smc"

swiftc -O -target arm64-apple-macosx14.0 -sdk "$SDK_PATH" \
  -framework IOKit -framework AppKit -framework SwiftUI \
  -parse-as-library \
  Sources/Fanny/SMC.swift Sources/Fanny/ControlCenterViews.swift Sources/Fanny/FannyApp.swift \
  -o "$MACOS_DIR/Fanny"

# Generate AppIcon.icns using AppKit + iconutil
ICONSET_DIR=$(mktemp -d)/AppIcon.iconset
mkdir -p "$ICONSET_DIR"

swift -e '
import AppKit

let targets: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]
let outDir = CommandLine.arguments[1]

for (filename, s) in targets {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: s,
        pixelsHigh: s,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { continue }
    rep.size = NSSize(width: s, height: s)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let size = CGFloat(s)
    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let path = NSBezierPath(roundedRect: rect.insetBy(dx: size * 0.06, dy: size * 0.06), xRadius: size * 0.22, yRadius: size * 0.22)
    let grad = NSGradient(colors: [
        NSColor(calibratedRed: 0.12, green: 0.45, blue: 0.96, alpha: 1.0),
        NSColor(calibratedRed: 0.06, green: 0.12, blue: 0.28, alpha: 1.0)
    ])!
    grad.draw(in: path, angle: -60)

    if let symbol = NSImage(systemSymbolName: "fan.fill", accessibilityDescription: nil) {
        let config = NSImage.SymbolConfiguration(pointSize: size * 0.52, weight: .semibold)
        let configured = symbol.withSymbolConfiguration(config) ?? symbol
        NSColor.white.set()
        let symRect = NSRect(
            x: (size - configured.size.width) / 2,
            y: (size - configured.size.height) / 2,
            width: configured.size.width,
            height: configured.size.height
        )
        configured.draw(in: symRect, from: .zero, operation: .sourceOver, fraction: 0.95)
    }
    NSGraphicsContext.restoreGraphicsState()

    if let png = rep.representation(using: .png, properties: [:]) {
        try? png.write(to: URL(fileURLWithPath: "\(outDir)/\(filename)"))
    }
}
' "$ICONSET_DIR"

iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns" || true

# Write Info.plist
cat > "$CONTENTS_DIR/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Fanny</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.fanny.controlcenter</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Fanny</string>
    <key>CFBundleDisplayName</key>
    <string>Fanny</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$BUNDLE_DIR"
echo "Built $BUNDLE_DIR successfully!"
