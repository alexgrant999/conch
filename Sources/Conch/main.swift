import AppKit

// Owner: shell agent. AppDelegate handles launch, including --smoke-test.

// `Conch new <folder>` talks to the running app and exits.
RemoteOpen.runCommandLine()
// `Conch voice-tools <socket>` carries messages between Claude and the running app.
VoiceBridge.runCommandLine()

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(ConchInfo.isIsolated ? .accessory : .regular)
    app.run()
}
