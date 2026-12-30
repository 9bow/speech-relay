import SwiftUI

struct RelayMenu: View {
    @Bindable var model: SessionModel
    @Binding var showingSettings: Bool
    @Environment(\.openWindow) private var openWindow

    private func showWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }

    var body: some View {
        Text(model.phase == .live ? ui("통역 중") : (model.active ? ui("처리 중...") : ui("대기 중")))
        Button(ui("Speech Relay 열기"), action: showWindow)
        Divider()
        if model.active {
            Button(ui("중지"), action: model.stop).disabled(model.phase == .saving)
        } else {
            Button(ui("통역 시작")) {
                showWindow()
                model.start(.meeting)
            }
            .disabled(showingSettings || model.needsPack || model.routeIssue != nil)
        }
        Group {
            languages(ui("내가 말할 언어"), selection: $model.source, other: $model.target)
            languages(ui("상대방이 들을 언어"), selection: $model.target, other: $model.source)
            if model.virtualMic != nil {
                Button(ui("가상 마이크 끄기"), action: model.disableMicrophone)
            } else if model.cableID.isEmpty {
                Button(ui("가상 마이크 켜기")) {
                    showWindow()
                    model.enableMicrophone()
                }
            }
        }
        .disabled(model.active || showingSettings)
        Divider()
        Button(ui("설정") + "...") {
            showWindow()
            showingSettings = true
        }
        .disabled(model.active || showingSettings)
        Button(ui("Speech Relay 종료")) { NSApp.terminate(nil) }
    }

    private func languages(_ title: String, selection: Binding<Language>, other: Binding<Language>) -> some View {
        Picker(title, selection: Binding(get: { selection.wrappedValue }, set: { choice in
            if choice == other.wrappedValue { other.wrappedValue = selection.wrappedValue }
            selection.wrappedValue = choice
            model.clear()
        })) {
            ForEach(Language.allCases) { Text($0.name).tag($0) }
        }.pickerStyle(.menu)
    }
}
