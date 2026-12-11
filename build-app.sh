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

# Generate cool turbine AppIcon.icns directly using CoreGraphics + ImageIO
swift -e '
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let targets: [(String, Int)] = [
    ("icp4", 16),
    ("icp5", 32),
    ("icp6", 64),
    ("ic07", 128),
    ("ic08", 256),
    ("ic09", 512),
    ("ic10", 1024)
]
let outPath = CommandLine.arguments[1]
let cs = CGColorSpaceCreateDeviceRGB()
var chunks = Data()

for (chunkType, s) in targets {
    guard let ctx = CGContext(
        data: nil,
        width: s,
        height: s,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: cs,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else { continue }

    let size = CGFloat(s)
    let pad = size * 0.06
    let rect = CGRect(x: pad, y: pad, width: size - pad * 2, height: size - pad * 2)
    let corner = size * 0.22
    let bgPath = CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil)

    // Squircle dark metallic background gradient
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.clip()
    let bgColors = [
        CGColor(red: 0.08, green: 0.14, blue: 0.28, alpha: 1.0),
        CGColor(red: 0.03, green: 0.05, blue: 0.10, alpha: 1.0)
    ] as CFArray
    if let grad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: size), end: CGPoint(x: size, y: 0), options: [])
    }
    ctx.restoreGState()

    // Subtle glowing cyan border
    ctx.saveGState()
    ctx.addPath(bgPath)
    ctx.setStrokeColor(CGColor(red: 0.20, green: 0.65, blue: 1.0, alpha: 0.45))
    ctx.setLineWidth(max(1.0, size * 0.018))
    ctx.strokePath()
    ctx.restoreGState()

    let center = CGPoint(x: size / 2, y: size / 2)
    let outerR = size * 0.34

    // Outer fan shroud ring
    ctx.saveGState()
    ctx.setStrokeColor(CGColor(red: 0.25, green: 0.72, blue: 1.0, alpha: 0.28))
    ctx.setLineWidth(max(1.0, size * 0.035))
    ctx.addArc(center: center, radius: outerR, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    ctx.strokePath()
    ctx.restoreGState()

    // 7 curved turbine blades
    let bladeCount = 7
    for i in 0..<bladeCount {
        let angle = CGFloat(i) * (2.0 * .pi / CGFloat(bladeCount))
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)

        let blade = CGMutablePath()
        let r0 = size * 0.08
        let r1 = size * 0.31
        blade.move(to: CGPoint(x: r0, y: -size * 0.02))
        blade.addQuadCurve(to: CGPoint(x: r1, y: size * 0.07), control: CGPoint(x: size * 0.20, y: -size * 0.09))
        blade.addQuadCurve(to: CGPoint(x: r0, y: size * 0.045), control: CGPoint(x: size * 0.22, y: size * 0.14))
        blade.closeSubpath()

        ctx.addPath(blade)
        ctx.clip()
        let bladeColors = [
            CGColor(red: 0.35, green: 0.85, blue: 1.0, alpha: 0.96),
            CGColor(red: 0.08, green: 0.42, blue: 0.95, alpha: 0.96)
        ] as CFArray
        if let bGrad = CGGradient(colorsSpace: cs, colors: bladeColors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(bGrad, start: CGPoint(x: r0, y: 0), end: CGPoint(x: r1, y: size * 0.08), options: [])
        }
        ctx.restoreGState()
    }

    // Center metallic hub
    let hubR = size * 0.105
    let hubRect = CGRect(x: center.x - hubR, y: center.y - hubR, width: hubR * 2, height: hubR * 2)
    ctx.saveGState()
    ctx.addEllipse(in: hubRect)
    ctx.clip()
    let hubColors = [
        CGColor(red: 0.95, green: 0.98, blue: 1.0, alpha: 1.0),
        CGColor(red: 0.55, green: 0.68, blue: 0.85, alpha: 1.0)
    ] as CFArray
    if let hGrad = CGGradient(colorsSpace: cs, colors: hubColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(hGrad, start: CGPoint(x: center.x - hubR, y: center.y + hubR), end: CGPoint(x: center.x + hubR, y: center.y - hubR), options: [])
    }
    ctx.restoreGState()

    let pngData = NSMutableData()
    if let cgImage = ctx.makeImage(),
       let dest = CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil) {
        CGImageDestinationAddImage(dest, cgImage, nil)
        if CGImageDestinationFinalize(dest) {
            chunks.append(contentsOf: chunkType.utf8)
            var chunkLen = UInt32(8 + pngData.length).bigEndian
            chunks.append(Data(bytes: &chunkLen, count: 4))
            chunks.append(pngData as Data)
        }
    }
}

var icns = Data("icns".utf8)
var totalLen = UInt32(8 + chunks.count).bigEndian
icns.append(Data(bytes: &totalLen, count: 4))
icns.append(chunks)
try icns.write(to: URL(fileURLWithPath: outPath))
' "$RESOURCES_DIR/AppIcon.icns"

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
    <key>LSMultipleInstancesProhibited</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

codesign --force --deep --sign - "$BUNDLE_DIR"
echo "Built $BUNDLE_DIR successfully!"
