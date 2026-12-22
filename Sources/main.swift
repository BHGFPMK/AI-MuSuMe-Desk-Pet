import AppKit

let hadOldLoginItem = Migration.run()

let app = NSApplication.shared
let delegate = AppDelegate()
if hadOldLoginItem {
    delegate.installLaunchAgent()
}
app.delegate = delegate
app.run()
