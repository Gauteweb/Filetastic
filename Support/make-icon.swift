// Tegner app-ikonet: tre mapper (blå, lilla og grønn, fargene fra temaene) stablet bak hverandre på mørk bakgrunn.
// Bruk: swift Support/make-icon.swift <utfil.png>
// Lag .icns av PNG-en (1024 px):
//   mkdir AppIcon.iconset
//   for s in 16 32 128 256 512; do
//     sips -z $s $s icon.png --out AppIcon.iconset/icon_${s}x${s}.png
//     sips -z $((s*2)) $((s*2)) icon.png --out AppIcon.iconset/icon_${s}x${s}@2x.png
//   done
//   iconutil -c icns AppIcon.iconset -o Support/AppIcon.icns
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

func fill(_ path: CGPath, _ hex: UInt32, _ alpha: CGFloat = 1) {
    ctx.addPath(path)
    ctx.setFillColor(color(hex, alpha))
    ctx.fillPath()
}

func stroke(_ path: CGPath, _ hex: UInt32, _ width: CGFloat) {
    ctx.addPath(path)
    ctx.setStrokeColor(color(hex))
    ctx.setLineWidth(width)
    ctx.strokePath()
}

let background: UInt32 = 0x132B29

// macOS-ikonrutenett: avrundet kvadrat på 824 px midt i 1024
let inset: CGFloat = 100
let body = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
fill(CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil), background)
stroke(CGPath(roundedRect: body.insetBy(dx: 6, dy: 6), cornerWidth: 180, cornerHeight: 180, transform: nil), 0xAB9977, 8)

/// En mappe (y oppover) med nedre venstre hjørne i [origin]: fanen bak, så selve mappen med en lysere kant øverst.
func folder(at origin: CGPoint, front: UInt32, tab: UInt32, edge: UInt32) {
    let w: CGFloat = 470, h: CGFloat = 330, r: CGFloat = 26
    let rect = CGRect(origin: origin, size: CGSize(width: w, height: h))

    let tabPath = CGMutablePath()
    tabPath.move(to: CGPoint(x: rect.minX, y: rect.maxY - 30))
    tabPath.addLine(to: CGPoint(x: rect.minX, y: rect.maxY + 42))
    tabPath.addLine(to: CGPoint(x: rect.minX + 170, y: rect.maxY + 42))
    tabPath.addLine(to: CGPoint(x: rect.minX + 215, y: rect.maxY + 6))
    tabPath.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY + 6))
    tabPath.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 30))
    tabPath.closeSubpath()

    // Mørk kontur rundt hele mappen skiller den fra mappen bak
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 30, color: color(0x000000, 0.45))
    fill(CGPath(roundedRect: rect.insetBy(dx: -14, dy: -14), cornerWidth: r + 14, cornerHeight: r + 14, transform: nil), background)
    ctx.restoreGState()
    ctx.addPath(tabPath)
    ctx.setStrokeColor(color(background))
    ctx.setLineWidth(28)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    fill(tabPath, tab)
    fill(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil), front)
    // Lys stripe øverst på framsiden
    let top = CGRect(x: rect.minX, y: rect.maxY - 22, width: w, height: 22)
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
    ctx.clip()
    fill(CGPath(rect: top, transform: nil), edge)
    ctx.restoreGState()
}

// Bakerst øverst til høyre, fremst nederst til venstre
let step = CGPoint(x: 70, y: 82)
let start = CGPoint(x: 512 - (470 + 2 * step.x) / 2, y: 512 - (330 + 42 + 2 * step.y) / 2 - 6)
folder(at: CGPoint(x: start.x + 2 * step.x, y: start.y + 2 * step.y), front: 0x5C9FD6, tab: 0x3F79AB, edge: 0x8FC4EE) // blå
folder(at: CGPoint(x: start.x + step.x, y: start.y + step.y), front: 0x9B7FD4, tab: 0x7259A8, edge: 0xC2AAF0)          // lilla
folder(at: start, front: 0x4FB88A, tab: 0x2F8A63, edge: 0x7FDDB0)                                                    // grønn

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("Skrev \(out)")
