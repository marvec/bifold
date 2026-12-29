// Draws the background of the disk image's window: Bifold's two panels in the Midnight skin, with an arrow
// from the app to the Applications folder. Finder puts the real icons on top, see scripts/dmg-layout.py.
//   swift scripts/dmg-background.swift <output.png> <scale>
import AppKit

let W: CGFloat = 680, H: CGFloat = 440            // the size of the window's content, as in dmg-layout.py
let pictureH = H + 20                             // spare: the title bar is thinner before macOS 26
let leftX: CGFloat = 170, rightX: CGFloat = 510   // centres of the icons
let iconY: CGFloat = 186

func hex(_ v: Int, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: a)
}
// BuiltinSkins.midnight
let panel = hex(0x0b2a7a), chrome = hex(0x081f5c), border = hex(0x7f9be6), accent = hex(0x2fb8c6), cell = hex(0x284b9e)
let text = hex(0xe6ebff), muted = hex(0x8b9ad0), yellow = hex(0xffe066), cursorText = hex(0x001428)

let scale = CGFloat(Double(CommandLine.arguments[2])!)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(pictureH * scale), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!.retagging(with: .sRGB)!
rep.size = NSSize(width: W, height: pictureH)
let bitmap = NSGraphicsContext(bitmapImageRep: rep)!
bitmap.cgContext.translateBy(x: 0, y: pictureH); bitmap.cgContext.scaleBy(x: 1, y: -1)
NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap.cgContext, flipped: true)

func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: NSColor) { c.setFill(); NSRect(x: x, y: y, width: w, height: h).fill() }
func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }
/// Text centred vertically on `midY`.
@discardableResult
func write(_ s: String, _ x: CGFloat, _ midY: CGFloat, _ font: NSFont, _ c: NSColor, centred: Bool = false) -> CGFloat {
    let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: c]), size = a.size()
    a.draw(at: NSPoint(x: centred ? x - size.width / 2 : x, y: midY - size.height / 2))
    return size.width
}
let ui = NSFont.systemFont(ofSize: 12), uiBold = NSFont.systemFont(ofSize: 12, weight: .semibold)
let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), monoBold = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)

fill(0, 0, W, H, panel)

// Tabs and paths; the left panel is the active one
fill(0, 0, W, 56, chrome)
for (x, name, path, active) in [(CGFloat(0), "Bifold", "/Volumes/Bifold", true), (W / 2, "Applications", "/Applications", false)] {
    let w = NSAttributedString(string: name, attributes: [.font: uiBold]).size().width + 24
    fill(x + 6, 5, w, 24, panel)
    fill(x + 6, 5, w, 2, active ? accent : muted)
    write(name, x + 18, 18, uiBold, active ? text : muted)
    write("+", x + 6 + w + 10, 17, ui, muted)
    write(path, x + 12, 43, mono, active ? text : muted)
}
fill(0, 29, W, 1, border)

// The app sits in a selected cell, Applications is where it should be dropped
let cellSize = NSSize(width: 168, height: 190)
func cellRect(_ x: CGFloat) -> NSRect { NSRect(x: x - cellSize.width / 2, y: iconY - 82, width: cellSize.width, height: cellSize.height) }
cell.setFill(); rounded(cellRect(leftX), 12).fill()
hex(0xffffff, 0.05).setFill(); rounded(cellRect(rightX), 12).fill()
let target = rounded(cellRect(rightX).insetBy(dx: 1, dy: 1), 11)
target.lineWidth = 2; target.setLineDash([7, 5], count: 2, phase: 0); accent.setStroke(); target.stroke()

// Finder writes the names black or white depending on the system's appearance: both can be read on this bar
hex(0x3f9fb0).setFill()
for x in [leftX, rightX] { rounded(NSRect(x: x - 60, y: iconY + 65, width: 120, height: 24), 6).fill() }

fill(W / 2 - 0.5, 0, 1, 348, border)

// The arrow, over the line between the panels
let arrow = NSBezierPath()
let tip = W / 2 + 46, tail = W / 2 - 46, neck = W / 2 + 12
arrow.move(to: NSPoint(x: tail, y: iconY - 9)); arrow.line(to: NSPoint(x: neck, y: iconY - 9))
arrow.line(to: NSPoint(x: neck, y: iconY - 28)); arrow.line(to: NSPoint(x: tip, y: iconY))
arrow.line(to: NSPoint(x: neck, y: iconY + 28)); arrow.line(to: NSPoint(x: neck, y: iconY + 9))
arrow.line(to: NSPoint(x: tail, y: iconY + 9)); arrow.close()
arrow.lineJoinStyle = .round
panel.setStroke(); arrow.lineWidth = 16; arrow.stroke()   // a gap in the line
yellow.setFill(); yellow.setStroke(); arrow.lineWidth = 5; arrow.stroke(); arrow.fill()

// Status lines
fill(0, 322, W, 26, chrome); fill(0, 322, W, 1, border); fill(W / 2 - 0.5, 322, 1, 26, border)
write("1 marked item", 12, 335, monoBold, yellow)
write("Drop it here", W / 2 + 12, 335, mono, muted)

// Command line
fill(0, 348, W, 64, .black)
let prompt = write("Bifold ❯ ", 12, 380, mono, accent)
write("Drag Bifold to Applications to install it", 12 + prompt, 380, monoBold, .white)

// Function keys
fill(0, 412, W, pictureH - 412, chrome)
let keys = ["Help", "Menu", "View", "Edit", "Copy", "RenMov", "Mkdir", "Delete", "PullDn", "Quit"]
for (i, k) in keys.enumerated() {
    let x = CGFloat(i) * W / 10
    let n: CGFloat = i == 9 ? 21 : 14
    write("\(i + 1)", x + 4, 426, .monospacedSystemFont(ofSize: 11, weight: .bold), text)
    hex(0x3f9fb0).setFill(); rounded(NSRect(x: x + n, y: 416, width: W / 10 - n - 2, height: 20), 3).fill()
    write(k, x + n + 5, 426, .systemFont(ofSize: 11), cursorText)
}

NSGraphicsContext.current!.flushGraphics()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
