import AppKit

AppPaths.migrateOldFolder() // before anything reads the folder

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let controller = AppController()
    app.delegate = controller
    app.setActivationPolicy(.accessory) // menu-bar only, no Dock icon
    app.run()
}
