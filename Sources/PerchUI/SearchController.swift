import Foundation
import PerchKit

/// Search's index and its latest answer, for the search screen on the Mac and the iPhone.
///
/// The screen hands it each change to the query. It waits until typing has paused for `pause`, then brings
/// the index up to date and searches off the main thread. A newer query cancels an older one that hasn't
/// finished, so a slow answer can never replace a newer one. The index is kept as long as the app runs, so
/// after the first search only files that changed are folded again (see `SearchIndex`).
@MainActor
public final class SearchController: ObservableObject {
    /// How long typing must pause before a search starts.
    nonisolated public static let defaultPause: Duration = .milliseconds(150)

    /// The latest answer. Its `query` says what it answers, which may be an older query while `isSearching`.
    @Published public private(set) var results = SearchIndex.Results.empty
    /// A query is waiting for its answer.
    @Published public private(set) var isSearching = false
    /// Searches that ran to the end and answered. Tests count them.
    public private(set) var searchesRun = 0

    private let pause: Duration
    private var index = SearchIndex()
    /// The latest update of the index, while one runs. Each update starts from the one before, so two never
    /// fold the same files at once.
    private var indexing: Task<SearchIndex, Never>?
    private var pending: Task<Void, Never>?

    public init(pause: Duration = SearchController.defaultPause) {
        self.pause = pause
    }

    /// Searches the notebook for `query` once typing pauses. Returns at once; `results` changes later.
    public func request(_ query: String, in model: AppModel) {
        let wanted = jsTrim(query)
        pending?.cancel()
        guard !wanted.isEmpty else {
            pending = nil
            if isSearching { isSearching = false }
            if results != .empty { results = .empty }
            return
        }
        // The same query again (the notebook changed under it) refreshes the results in place, quietly.
        let refreshing = wanted == results.query && !isSearching
        if !refreshing, !isSearching { isSearching = true }
        let pause = pause
        pending = Task { [weak self, weak model] in
            if pause > .zero { try? await Task.sleep(for: pause) }
            guard !Task.isCancelled, let self, let model else { return }
            let index = await self.currentIndex(for: model)
            guard !Task.isCancelled else { return }
            guard let found = await Self.search(index, for: wanted), !Task.isCancelled else { return }
            self.searchesRun += 1
            if found != self.results { self.results = found }
            self.isSearching = false
        }
    }

    /// Builds the index before anything is typed, so the first letter doesn't wait for it.
    public func prepare(_ model: AppModel) {
        Task { [weak self, weak model] in
            guard let self, let model else { return }
            _ = await self.currentIndex(for: model)
        }
    }

    /// The answer now, worked out on this thread. For `AppModel.search` and tests; the screen uses `request`.
    public func searchNow(_ query: String, in model: AppModel, limit: Int = SearchIndex.shownLimit) -> SearchIndex.Results {
        index.update(files: model.files, texts: model.texts, tasks: model.tasks)
        return index.search(query, limit: limit) ?? .empty
    }

    /// The index, brought up to date with the notebook as it is now, off the main thread.
    private func currentIndex(for model: AppModel) async -> SearchIndex {
        let files = model.files, texts = model.texts, tasks = model.tasks
        let previous = indexing
        let start = index
        let update = Task.detached(priority: .userInitiated) {
            var index = await previous?.value ?? start
            index.update(files: files, texts: texts, tasks: tasks)
            return index
        }
        indexing = update
        let updated = await update.value
        // A newer update started meanwhile: it began from this one, and it will store itself.
        if indexing == update {
            index = updated
            indexing = nil
        }
        return updated
    }

    /// The search itself, off the main thread. It stops, and says nothing, once its task is cancelled.
    @concurrent
    private nonisolated static func search(_ index: SearchIndex, for query: String) async -> SearchIndex.Results? {
        index.search(query, isCancelled: { Task.isCancelled })
    }
}
