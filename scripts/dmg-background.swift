// 画 dmg 窗口的背景：左边放 app，右边放“应用程序”，中间一个箭头。用法：swift scripts/dmg-background.swift 输出.tiff
// 普通屏和高分屏各一份，合在一个文件里，访达会自己选。
import AppKit

let size = NSSize(width: 640, height: 400)
let text = NSColor(srgbRed: 0.13, green: 0.16, blue: 0.22, alpha: 1)

func draw(_ string: String, size fontSize: CGFloat, weight: NSFont.Weight, y: CGFloat, alpha: CGFloat = 1) {
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineSpacing = 3
    let line = NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: fontSize, weight: weight), .foregroundColor: text.withAlphaComponent(alpha), .paragraphStyle: style
    ])
    let height = line.boundingRect(with: NSSize(width: size.width - 80, height: 100), options: .usesLineFragmentOrigin).height
    line.draw(with: NSRect(x: 40, y: y, width: size.width - 80, height: height), options: .usesLineFragmentOrigin)
}

func picture(scale: Int) -> NSBitmapImageRep {
    let image = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    image.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
    NSGradient(starting: NSColor(srgbRed: 0.95, green: 0.96, blue: 0.99, alpha: 1), ending: NSColor(srgbRed: 0.84, green: 0.88, blue: 0.96, alpha: 1))!
        .draw(in: NSRect(origin: .zero, size: size), angle: -90)

    // 坐标从左下角算起，图标的中心在上面往下 180 的地方。
    draw("把 BubbleShell 拖到“应用程序”里", size: 20, weight: .semibold, y: 340)
    let arrow = NSBezierPath()
    arrow.lineWidth = 7
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 278, y: 220))
    arrow.line(to: NSPoint(x: 362, y: 220))
    arrow.move(to: NSPoint(x: 338, y: 244))
    arrow.line(to: NSPoint(x: 362, y: 220))
    arrow.line(to: NSPoint(x: 338, y: 196))
    NSColor(srgbRed: 0.24, green: 0.45, blue: 0.93, alpha: 1).setStroke()
    arrow.stroke()
    draw("第一次打开会被系统拦下，点“完成”。\n再到 系统设置 > 隐私与安全性，在最下面点“仍要打开”。", size: 13, weight: .regular, y: 36, alpha: 0.85)
    NSGraphicsContext.restoreGraphicsState()
    return image
}

guard CommandLine.arguments.count == 2 else { fatalError("用法：swift scripts/dmg-background.swift 输出.tiff") }
let data = NSBitmapImageRep.representationOfImageReps(in: [picture(scale: 1), picture(scale: 2)], using: .tiff, properties: [:])!
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
