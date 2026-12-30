import Foundation
import OSTCore
import OSTDownloader

// The model catalog is bundled with the app. Only the selected, pinned weights go online.
struct ModelLibrary: Sendable {
    let root: URL
    let catalog: ModelCatalog
    private let installer: ModelInstaller

    init(root: URL = URL.applicationSupportDirectory.appending(path: "Speech Relay", directoryHint: .isDirectory),
         downloader: any FileDownloading = ResumableFileDownloader()) {
        self.root = root
        let catalog = (try? Self.loadCatalog()) ?? ModelCatalog(schemaVersion: 1, models: [])
        self.catalog = catalog
        installer = ModelInstaller(catalog: catalog, containerURL: root, downloader: downloader)
    }

    private static func loadCatalog() throws -> ModelCatalog {
        let all: ModelCatalog
        if Bundle.main.bundleURL.pathExtension == "app" {
            guard let url = Bundle.main.url(forResource: "ModelCatalog", withExtension: "json")
            else { throw ModelCatalogError.resourceUnavailable }
            all = try ModelCatalog.decode(Data(contentsOf: url))
        } else {
            all = try ModelCatalog.bundled()
        }
        let ids = Set(RecognitionModel.allCases.map(\.rawValue) + TranslationModel.allCases.map(\.rawValue))
        return ModelCatalog(schemaVersion: all.schemaVersion, models: all.models.filter { ids.contains($0.id) })
    }

    func descriptor(_ id: String) -> ModelDescriptor? { catalog.models.first { $0.id == id } }

    func installed(_ id: String) -> URL? {
        guard let item = descriptor(id) else { return nil }
        return ModelStoreLayout.installedDirectory(for: item, in: root)
    }

    // A truncated file or a stale download must never be passed to the MLX loader.
    func verifiedDirectory(_ id: String) async throws -> URL {
        guard let item = descriptor(id), let url = installed(id) else {
            throw RelayError.missingModel
        }
        return try await Task.detached(priority: .userInitiated) {
            do {
                for file in item.files {
                    try FileHashVerifier.verify(url.appending(path: file.path), descriptor: file)
                }
            } catch {
                throw RelayError.invalidModel
            }
            return url
        }.value
    }

    @MainActor
    func download(_ id: String, progress: (ModelDownloadStatus) -> Void) async throws {
        guard let item = descriptor(id) else { throw RelayError("모델 목록을 찾지 못했습니다.") }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let request = try await installer.install(modelID: item.id, revision: item.revision,
                                                  allowedFiles: item.files.map(\.path))
        do {
            while true {
                try Task.checkCancellation()
                let status = try await installer.status(requestID: request)
                progress(status)
                switch status.phase {
                case .completed: return
                case .cancelled: throw CancellationError()
                case .failed:
                    throw RelayError("모델 다운로드 또는 검증에 실패했습니다. 인터넷 연결과 디스크 여유 공간을 확인하고 다시 시도하세요.")
                default: try await Task.sleep(for: .milliseconds(200))
                }
            }
        } catch is CancellationError {
            try? await installer.cancel(requestID: request)
            // OST reuses a pending request. Don't let a quick retry reattach to the cancelled transfer.
            // Poll in a new task so the cancelling caller cannot interrupt the cleanup.
            await Task {
                while let status = try? await installer.status(requestID: request),
                      ![.completed, .cancelled, .failed].contains(status.phase) {
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }.value
            throw CancellationError()
        }
    }

    func delete(_ id: String) async throws {
        guard let item = descriptor(id) else { throw RelayError("모델 목록을 찾지 못했습니다.") }
        try await installer.delete(modelID: id, revision: item.revision)
    }
}
