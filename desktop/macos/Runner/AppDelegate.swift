import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // Returning true on macOS causes AppKit to immediately terminate the process when
    // `windowManager.hide()` calls `mainWindow.orderOut(nil)` for close-to-tray mode.
    // Normal exit (when closeToTray == false or via Tray -> Quit) is explicitly handled
    // by TrayService._forceExit() -> windowManager.destroy() / NSApp.terminate(nil).
    return false
  }

  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      if let win = mainFlutterWindow ?? sender.windows.first(where: { $0 is MainFlutterWindow }) {
        win.makeKeyAndOrderFront(nil)
      }
      sender.activate(ignoringOtherApps: true)
    }
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
