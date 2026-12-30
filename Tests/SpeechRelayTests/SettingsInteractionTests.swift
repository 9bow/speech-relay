import SwiftUI
import Testing
@testable import SpeechRelay

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"] != nil))
struct SettingsInteractionTests {
    // Exercise the SwiftUI bindings in a private offscreen window. Never edit application preferences.
    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func savingDependsOnDownloadedFiles(installed: Bool) async throws {
        let path = try #require(ProcessInfo.processInfo.environment["RELAY_MLX_MODELS"])
        let root = installed ? URL(filePath: path) : URL(filePath: "/tmp").appending(path: UUID().uuidString)
        let library = ModelLibrary(root: root)
        let store = MemoryDefaults()
        let model = SessionModel(defaults: store, phononPack: PhononPackTests.pack, library: library)
        _ = NSApplication.shared
        let host = NSHostingView(rootView: SettingsView(model: model))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        window.display()

        func views(_ node: NSView) -> [NSView] { [node] + node.subviews.flatMap { views($0) } }
        let pickers = views(host).compactMap { $0 as? NSPopUpButton }
        let tabs = try #require(views(host).compactMap { $0 as? NSSegmentedControl }.first { $0.segmentCount == 4 })
        try #require(pickers.count == 2)
        let expected = ModelSettings(recognition: .qwen4, translation: .qwenSmall, keywords: "Speech Relay\n회의")
        for (picker, title) in zip(pickers, [expected.recognition.title, expected.translation.title]) {
            let menu = try #require(picker.menu)
            let index = try #require(picker.itemTitles.firstIndex(of: title))
            menu.performActionForItem(at: index)
            for _ in 0..<50 where picker.title != title { try await Task.sleep(for: .milliseconds(20)) }
            try #require(picker.title == title)
        }

        tabs.selectedSegment = 1
        tabs.sendAction(tabs.action, to: tabs.target)
        for _ in 0..<50 where !views(host).contains(where: { $0 is NSTextView }) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let editor = try #require(views(host).compactMap { $0 as? NSTextView }.first)
        editor.insertText("Speech   Relay\nspeech relay\n회의", replacementRange: NSRange(location: 0, length: 0))
        try await Task.sleep(for: .milliseconds(100))
        let save = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        _ = window.performKeyEquivalent(with: save)
        try await Task.sleep(for: .milliseconds(100))
        let reopened = SessionModel(defaults: store, library: library)
        #expect(reopened.models == (installed ? expected : ModelSettings()))
        #expect(model.diagnostics.entries.contains { $0.event == .settingsSaved } == installed)
        if !installed { #expect(!FileManager.default.fileExists(atPath: root.path)) }
    }
}
