// 界面检查用的小工具：通过系统的辅助功能接口读窗口里的内容、点按钮。比 AppleScript 快得多。
// 用法：ax dump|press|click|scroll|pick 进程编号 窗口 [文字]，或者 ax check-icons
// 窗口写标题的一部分，"-" 是最前面的，"sheet" 是最前面的窗口上弹出的那一层。
import AppKit
import ApplicationServices

func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var result: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success ? result : nil
}

func text(_ element: AXUIElement, _ name: String) -> String {
    switch value(element, name) {
    case let text as String: return text
    case let number as NSNumber: return number.stringValue
    default: return ""
    }
}

func children(_ element: AXUIElement) -> [AXUIElement] { value(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] }

/// 从上到下，把里面的每个控件都看一遍。做完了返回 true。
@discardableResult
func walk(_ element: AXUIElement, depth: Int = 0, _ visit: (AXUIElement) -> Bool) -> Bool {
    if visit(element) { return true }
    guard depth < 60 else { return false }
    return children(element).contains { walk($0, depth: depth + 1, visit) }
}

func labels(_ element: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXIdentifierAttribute, kAXValueAttribute].map { text(element, $0) }
}

let arguments = CommandLine.arguments
// GitHub 的 macos-26-intel 机器上，系统的图标服务常常一直不回应，这时任何 app 弹提醒都会卡住。先确认它能用，60 秒没回应就算不行。
if arguments.dropFirst().first == "check-icons" {
    alarm(60)
    _ = NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app").tiffRepresentation
    exit(0)
}
guard arguments.count >= 4, let pid = pid_t(arguments[2]) else { fatalError("用法：ax dump|press|click|scroll|pick 进程编号 窗口 [文字]") }
guard AXIsProcessTrusted() else {
    print("没有辅助功能权限")
    exit(3)
}

/// 真的用鼠标点一下控件的中间，宽的可以只点靠左的地方。
func click(_ element: AXUIElement, within width: CGFloat = .infinity) -> Bool {
    guard let position = value(element, kAXPositionAttribute), let size = value(element, kAXSizeAttribute) else { return false }
    var point = CGPoint.zero, area = CGSize.zero
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &area)
    let middle = CGPoint(x: point.x + min(area.width / 2, width), y: point.y + area.height / 2)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: middle, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
    }
    return true
}

let app = AXUIElementCreateApplication(pid)
var windows: [AXUIElement] = []
// app 刚打开或正忙时，系统会说一个窗口都没有，等它一会儿。
for _ in 1...20 {
    windows = value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
    if !windows.isEmpty { break }
    usleep(500_000)
}
var window = windows.first
if arguments[3] == "sheet" {
    window = windows.lazy.compactMap { children($0).first { text($0, kAXRoleAttribute) == kAXSheetRole } }.first
} else if arguments[3] != "-" {
    window = windows.first { text($0, kAXTitleAttribute).contains(arguments[3]) }
}
guard let window else {
    print("没有找到窗口“\(arguments[3])”，现有：\(windows.map { text($0, kAXTitleAttribute) })")
    exit(2)
}

switch arguments[1] {
case "dump":
    walk(window) { element in
        print(([text(element, kAXRoleAttribute)] + labels(element)).joined(separator: " | "))
        return false
    }
case "press":
    let wanted = arguments[4]
    let roles = ["AXButton", "AXRadioButton", "AXLink", "AXCheckBox", "AXMenuButton", "AXDisclosureTriangle"]
    var isPressed = false
    // 先找完全一样的，再找包含的。
    for isExact in [true, false] where !isPressed {
        isPressed = walk(window) { element in
            guard roles.contains(text(element, kAXRoleAttribute)),
                  labels(element).contains(where: { isExact ? $0 == wanted : $0.contains(wanted) })
            else { return false }
            // 点了以后 app 退出或弹出窗口时，系统会说没等到回应，那也是点到了。
            return [.success, .cannotComplete].contains(AXUIElementPerformAction(element, kAXPressAction as CFString))
        }
    }
    if !isPressed { print("没有“\(wanted)”这个按钮"); exit(1) }
case "click":
    // 点输入框或下拉菜单，后面接着用键盘。
    let wanted = arguments[4]
    let isFound = walk(window) { element in
        ["AXTextField", "AXTextArea", "AXPopUpButton", "AXMenuButton"].contains(text(element, kAXRoleAttribute))
            && labels(element).contains(wanted) && click(element)
    }
    if !isFound { print("没有“\(wanted)”这个输入框"); exit(1) }
case "scroll":
    // 把最右边那一栏滚动到某个位置，0 是最上面，1 是最下面。
    var bars: [AXUIElement] = []
    walk(window) { element in
        if text(element, kAXRoleAttribute) == kAXScrollBarRole { bars.append(element) }
        return false
    }
    guard let bar = bars.last, let position = Double(arguments[4]),
          AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, position as CFNumber) == .success
    else { print("没能滚动"); exit(1) }
case "pick":
    // 点一下某段文字所在的位置，用来选列表里的一行。
    let isFound = walk(window) { element in
        text(element, kAXRoleAttribute) == kAXStaticTextRole && text(element, kAXValueAttribute) == arguments[4] && click(element, within: 20)
    }
    if !isFound { print("没有找到“\(arguments[4])”"); exit(1) }
default: fatalError("不认识 \(arguments[1])")
}
