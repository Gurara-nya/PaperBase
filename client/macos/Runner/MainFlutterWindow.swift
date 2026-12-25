import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let controller = FlutterViewController()
    // What is seen where nothing is drawn yet; black by default.
    controller.backgroundColor = .windowBackgroundColor
    let windowFrame = self.frame
    self.contentViewController = controller
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: controller)
    PaperBaseFileOpener.shared.attach(messenger: controller.engine.binaryMessenger)

    // There is one window, so the menus need nothing about tabs of them.
    NSWindow.allowsAutomaticWindowTabbing = false

    super.awakeFromNib()

    // The window is hidden at first (see MainMenu.xib): the app puts it where it was last time
    // and shows it once there is something to see, so that nothing leaps. A hidden window does not
    // start the engine by itself. The engine looks at the menu bar, which is there only after this.
    DispatchQueue.main.async {
      controller.engine.run(withEntrypoint: nil)
    }
    // Whatever goes wrong before that, there is to be a window.
    DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
      guard let window = self, !window.isVisible, !window.isMiniaturized, !NSApp.isHidden else {
        return
      }
      window.makeKeyAndOrderFront(nil)
    }
  }
}
