import Foundation
import Observation

@MainActor
@Observable
final class MusicDetailViewModel {
    let reference: MusicReference
    private(set) var detail: MusicDetail?
    private(set) var recommendedVideos: [MusicRecommendVideo] = []
    private(set) var isLoading = false
    private(set) var hasAttemptedLoad = false
    private(set) var failure: String?
    @ObservationIgnored private var requestID: UUID?
    @ObservationIgnored private var requestTask: Task<MusicDetail, any Error>?
    @ObservationIgnored private var recommendTask: Task<Void, Never>?

    init(reference: MusicReference) {
        self.reference = reference
    }

    func load() async {
        guard !Task.isCancelled, !isLoading, detail == nil else { return }
        let identifier = UUID()
        requestID = identifier
        hasAttemptedLoad = true
        isLoading = true
        failure = nil
        let musicID = reference.musicID
        let detailTask = Task { try await MusicAPI.detail(musicID: musicID) }
        requestTask = detailTask

        do {
            let resolvedDetail = try await withTaskCancellationHandler {
                try await detailTask.value
            } onCancel: {
                detailTask.cancel()
            }
            guard !Task.isCancelled, requestID == identifier else { return }
            detail = resolvedDetail
            isLoading = false
            requestTask = nil

            recommendTask?.cancel()
            recommendTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let videos = (try? await MusicAPI.recommendVideos(musicID: musicID, pageSize: 12)) ?? []
                guard !Task.isCancelled, self.requestID == identifier else { return }
                self.recommendedVideos = videos
            }
        } catch {
            if requestID == identifier {
                requestID = nil
                requestTask = nil
                isLoading = false
            }
            guard !Task.isCancelled,
                  !(error is CancellationError),
                  (error as? BiliError)?.isCancellation != true else { return }
            failure = error.localizedDescription
        }
    }

    func cancel() {
        requestID = nil
        requestTask?.cancel()
        requestTask = nil
        recommendTask?.cancel()
        recommendTask = nil
        isLoading = false
    }
}
