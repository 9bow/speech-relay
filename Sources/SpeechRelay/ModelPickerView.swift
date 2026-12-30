import OSTCore
import SwiftUI
import Translation

struct ModelPickerView: View {
    let model: SessionModel
    @Binding var selection: ModelSettings
    @Binding var busy: Bool
    @Binding var error: String?

    private enum Status { case checking, ready, missing, unavailable }
    private enum Operation { case download, delete }
    @State private var speech: Status = .checking
    @State private var translation: Status = .checking
    @State private var pending: Operation?
    @State private var activeID = ""
    @State private var transfer: Task<Void, Never>?
    @State private var progress: ModelDownloadStatus?
    @State private var installation: TranslationSession.Configuration?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            card(ui("음성 인식 및 받아쓰기"), icon: "waveform", id: selection.recognition.rawValue,
                 status: speech, detail: speechDetail) {
                Picker(ui("받아쓰기 모델"), selection: $selection.recognition) {
                    ForEach(RecognitionModel.allCases, id: \.self) { item in
                        Text(item.title).tag(item).disabled(item.isMLX && model.source.mlxLanguage == nil)
                    }
                }
            }
            card(ui("번역"), icon: "character.bubble", id: selection.translation.rawValue,
                 status: translation, detail: translationDetail) {
                Picker(ui("번역 모델"), selection: $selection.translation) {
                    ForEach(TranslationModel.allCases, id: \.self) { item in
                        Text(item.title).tag(item)
                            .disabled((item.isMLX && (model.source.mlxLanguage == nil || model.target.mlxLanguage == nil))
                                      || (item == .highFidelity && !TranslationModel.supportsHighFidelity))
                    }
                }
            }
            HStack {
                Text(ui("MLX 지원 언어  한국어, 영어, 일본어, 중국어"))
                Spacer()
                if let notices = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt") {
                    Button(ui("라이선스 보기")) { NSWorkspace.shared.open(notices) }.buttonStyle(.link)
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
        .task(id: selection) {
            error = nil
            speech = .checking
            translation = .checking
            await refresh()
        }
        .alert(pending == .delete ? ui("모델을 삭제할까요?") : ui("MLX 모델 다운로드"),
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { operation in
            Button(ui("취소"), role: .cancel) {}
            if operation == .delete {
                Button(ui("삭제"), role: .destructive) { run(.delete) }
            } else {
                Button(ui("동의하고 다운로드")) { run(.download) }
            }
        } message: { operation in
            if let item = model.library.descriptor(activeID) {
                let size = ByteCountFormatter.string(fromByteCount: item.downloadBytes, countStyle: .file)
                Text(operation == .delete
                     ? "\(item.id) (\(size))\n" + ui("다시 사용하려면 다운로드해야 합니다. 저장한 녹음과 문서는 유지됩니다.")
                     : "\(item.id) (\(size))\n" + ui("Hugging Face에서 모델 파일을 받습니다. Apache License 2.0이 적용됩니다. 음성, 대화문, 키워드는 전송하지 않습니다."))
            }
        }
        .translationTask(installation) { @Sendable session in
            do {
                try await session.prepareTranslation()
                await finish(nil)
            } catch {
                await finish(error)
            }
        }
        .onDisappear { transfer?.cancel() }
    }

    private var speechDetail: String {
        switch selection.recognition {
        case .speech: ui("기본 모델입니다. 한국어는 문장 경계와 단어 시간을 함께 확인합니다.")
        case .dictation: ui("이름과 전문 용어가 자주 나오면 키워드 탭에서 인식 힌트를 추가하세요.")
        default: ui("말이 잠시 멈추면 키워드를 반영해 받아쓰기를 확정합니다.")
        }
    }

    private var translationDetail: String {
        switch selection.translation {
        case .lowLatency: ui("통역 지연을 줄이는 데 적합한 기본 모델입니다.")
        case .highFidelity: ui("Apple Intelligence를 사용할 수 없으면 Apple이 저지연 번역을 사용합니다.")
        default: ui("실험용 모델입니다. 회의 전 예문으로 번역 품질과 속도를 확인하세요.")
        }
    }

    private func card(_ title: String, icon: String, id: String, status: Status, detail: String,
                      @ViewBuilder picker: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(title, systemImage: icon).font(.headline)
                Spacer()
                if busy && activeID == id {
                    ProgressView().controlSize(.small)
                    if let progress {
                        Text(progress.phase == .verifying ? ui("검증 중") : ui("다운로드 중"))
                        ProgressView(value: Double(progress.completedBytes), total: Double(progress.totalBytes))
                            .frame(width: 108)
                        Button(ui("중단")) { transfer?.cancel() }
                    } else { Text(ui("처리 중")) }
                } else {
                    controls(id, status)
                }
            }
            .frame(height: 24).controlSize(.small)
            picker().labelsHidden().frame(maxWidth: .infinity, alignment: .leading).disabled(busy)
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(15)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary))
    }

    @ViewBuilder private func controls(_ id: String, _ status: Status) -> some View {
        switch status {
        case .checking: ProgressView().controlSize(.small)
        case .ready:
            Label(ui("사용 가능"), systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
            if let folder = model.library.installed(id) {
                Button(ui("폴더 열기")) { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                Button(ui("삭제...")) { activeID = id; pending = .delete }.disabled(busy)
            }
        case .missing:
            if let item = model.library.descriptor(id) {
                Text(ByteCountFormatter.string(fromByteCount: item.downloadBytes, countStyle: .file))
                    .foregroundStyle(.secondary)
            }
            Button(ui("다운로드"), systemImage: "arrow.down.circle") {
                activeID = id
                if model.library.descriptor(id) != nil { pending = .download }
                else { run(.download) }
            }.disabled(busy)
        case .unavailable: Text(ui("지원하지 않음")).foregroundStyle(.secondary)
        }
    }

    private func refresh() async {
        let speechState: Status
        let translationState: Status
        if selection.recognition.isMLX {
            speechState = localStatus(selection.recognition.rawValue)
        } else if let module = try? await AppleSpeechModule.make(model.source, model: selection.recognition) {
            speechState = await module.installed ? .ready : .missing
        } else {
            speechState = .unavailable
        }
        if selection.translation.isMLX {
            translationState = localStatus(selection.translation.rawValue)
        } else {
            translationState = switch await selection.translation.status(source: model.source, target: model.target) {
            case .installed: .ready
            case .supported: .missing
            default: .unavailable
            }
        }
        guard !Task.isCancelled else { return }
        speech = speechState
        translation = translationState
    }

    private func localStatus(_ id: String) -> Status {
        guard model.library.descriptor(id) != nil else { return .unavailable }
        return model.library.installed(id) == nil ? .missing : .ready
    }

    private func run(_ operation: Operation) {
        guard !busy else { return }
        busy = true
        error = nil
        if operation == .download { model.note(.downloadStarted, models: selection) }
        if activeID == selection.translation.rawValue && !selection.translation.isMLX {
            installation = selection.translation.configuration(source: model.source, target: model.target)
            return
        }
        transfer = Task {
            do {
                if operation == .delete {
                    try await model.library.delete(activeID)
                } else if activeID == selection.recognition.rawValue && !selection.recognition.isMLX {
                    let module = try await AppleSpeechModule.make(model.source, model: selection.recognition)
                    try await module.install()
                } else {
                    try await model.library.download(activeID) { progress = $0 }
                }
                await finish(nil, deleting: operation == .delete)
            } catch {
                await finish(error, deleting: operation == .delete)
            }
        }
    }

    private func finish(_ failure: Error?, deleting: Bool = false) async {
        if failure is CancellationError {
            model.note(.downloadCancelled, models: selection)
            error = ui("다운로드를 중단했습니다. 다시 누르면 받은 파일부터 확인합니다.")
        } else if let failure {
            model.note(deleting ? .failed : .downloadFailed, models: selection, error: failure)
            error = failure.localizedDescription
        } else {
            model.note(deleting ? .modelDeleted : .downloadCompleted, models: selection)
        }
        progress = nil
        transfer = nil
        await refresh()
        installation = nil
        busy = false
    }
}
