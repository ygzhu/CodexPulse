import Foundation
import JavaScriptCore

let context = JSGlobalContextCreate(nil)
defer { JSGlobalContextRelease(context) }
for file in CommandLine.arguments.dropFirst() {
    let script = try String(contentsOfFile: file, encoding: .utf8)
    let source = JSStringCreateWithUTF8CString(script)
    defer { JSStringRelease(source) }
    var exception: JSValueRef?
    guard JSCheckScriptSyntax(context, source, nil, 1, &exception) else {
        let message = JSValueToStringCopy(context, exception, nil)
        fatalError("\(file): \(JSStringCopyCFString(nil, message) as String)")
    }
}
