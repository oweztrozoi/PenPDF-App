import Combine
import Foundation

/// What the library screen draws from: a copy of the documents and folders, taken a moment after the library
/// changed and only while the screen can be seen. While the reader lies over the library (`paused`), every stroke
/// changes a document; the screen behind it then does nothing at all and catches up once when the reader closes.
/// The pages ask for what they show (`memo`): worked out once per state of the library, not in every body.
@MainActor
final class LibraryIndex: ObservableObject {
    @Published private(set) var docs: [Doc] = []
    @Published private(set) var folders: [[String]] = []
    /// False until the library was read once: no empty library flashes up at the start.
    @Published private(set) var ready = false
    @Published private(set) var trashCount = 0
    @Published private(set) var saveFailure: String?
    /// Counts up when the pictures may have been drawn anew (AppModel announces each), so that the visible ones look
    /// again; off the main thread, and only at their file's date (LibraryPictures).
    @Published private(set) var pictures = 0

    /// The reader lies over the library.
    var paused = false {
        didSet {
            guard oldValue != paused, !paused else { return }
            if stale { refresh() }
            pictures &+= 1
        }
    }

    private weak var library: Library?
    private var observers: Set<AnyCancellable> = []
    private var stale = false
    private var cache: [String: Any] = [:]

    /// Takes the library of `model`, once.
    func attach(_ model: AppModel) {
        guard library == nil else { return }
        let library = model.library
        self.library = library
        refresh()
        library.$docs.combineLatest(library.$folders)
            .dropFirst()
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.changed() }
            .store(in: &observers)
        library.$trash.map(\.count).removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] count in self?.trashCount = count }
            .store(in: &observers)
        library.$saveFailure.removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] failure in self?.saveFailure = failure }
            .store(in: &observers)
        model.objectWillChange
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, !self.paused else { return }
                self.pictures &+= 1
            }
            .store(in: &observers)
    }

    private func changed() {
        if paused { stale = true } else { refresh() }
    }

    /// Takes the library's state over; publishes only what differs.
    func refresh() {
        guard let library else { return }
        stale = false
        let docs = library.docs, folders = library.folders
        if docs != self.docs || folders != self.folders || !ready {
            cache = [:]
            if docs != self.docs { self.docs = docs }
            if folders != self.folders { self.folders = folders }
        }
        if !ready { ready = true }
    }

    /// `make` worked out once for this state of the library and `key` (which must name everything else it depends on).
    func memo<T>(_ key: String, _ make: () -> T) -> T {
        if let known = cache[key] as? T { return known }
        let value = make()
        cache[key] = value
        return value
    }

    // MARK: What the pages ask for

    func contents(at path: [String], order: LibraryTree.Order) -> LibraryTree.Contents {
        memo("contents|\(order.rawValue)|\(FolderName.keys(path).joined(separator: "/"))") {
            LibraryTree.contents(of: docs, folders: folders, at: path, order: order)
        }
    }

    var resume: [Doc] { memo("resume") { LibraryHome.resume(docs) } }

    var counts: [LibraryHome.Filter: Int] { memo("counts") { LibraryHome.counts(docs) } }

    func found(query: String, filter: LibraryHome.Filter?, in scope: [String], order: LibraryTree.Order) -> [Doc] {
        memo("found|\(query)|\(filter?.rawValue ?? "")|\(order.rawValue)|\(FolderName.keys(scope).joined(separator: "/"))") {
            LibraryHome.found(docs, query: query, filter: filter, in: scope, order: order)
        }
    }

    func foundFolders(query: String, in scope: [String]) -> [LibraryTree.Folder] {
        memo("folders|\(query)|\(FolderName.keys(scope).joined(separator: "/"))") {
            LibraryHome.foundFolders(docs, folders: folders, query: query, in: scope)
        }
    }

    /// The documents with a conflict not looked at yet, and those whose upload failed, for the notice bar.
    var problems: (conflicts: [LibraryHome.NoticeInput.Conflict], failed: [String]) {
        memo("problems") {
            let conflicts = docs.compactMap { doc -> LibraryHome.NoticeInput.Conflict? in
                guard let conflict = doc.notesConflict, conflict.seen != true else { return nil }
                return .init(id: doc.id, name: doc.name, otherName: conflict.otherName, ownName: conflict.ownName)
            }
            return (conflicts, docs.filter { $0.lastError != nil }.map(\.name))
        }
    }
}
