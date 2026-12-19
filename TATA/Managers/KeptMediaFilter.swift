import Foundation

@MainActor
final class KeptMediaFilter {
    static let enabledKey = "excludeKeptMediaFromTimelineAndCategories"
    private let store: ReviewStore
    private(set) var identifiers: Set<String>
    private(set) var revision = 0

    init(store: ReviewStore, identifiers: Set<String>) {
        self.store = store
        self.identifiers = identifiers
    }

    var visibleRevision: Int? {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: SwipeViewModel.rememberKeptMediaKey),
              defaults.object(forKey: Self.enabledKey) as? Bool ?? true else { return nil }
        return revision
    }

    var excludedIdentifiers: Set<String> {
        visibleRevision == nil ? [] : identifiers
    }

    func keep(_ id: String) {
        guard identifiers.insert(id).inserted else { return }
        revision += 1
        store.submit(.keep(id))
    }

    func forget(_ id: String) {
        guard identifiers.remove(id) != nil else { return }
        revision += 1
        store.submit(.forget(id))
    }

    func clear() {
        identifiers.removeAll()
        revision += 1
        store.submit(.clearKept)
    }
}
