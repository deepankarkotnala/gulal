import Foundation
import PhoteryCore

/// Opens photos a few at a time and keeps those around the current one ready, so that stepping through a shoot
/// doesn't have to wait. Photos that were passed by before their turn came are never opened.
@MainActor
final class PhotoLoader {
    private var ready: [Photo] = []                 // least recently used first
    private var wanted: [URL] = []                  // most important first
    private var running: Set<URL> = []
    private var waiting: [URL: [CheckedContinuation<Photo, Error>]] = [:]
    private let keep = 6, atOnce = 3
    /// How many screen pixels there are for a photo. A copy of exactly the right size is made along with opening it.
    var room = CGSize.zero
    /// Zoomed in, the photo that comes next is also decoded at full size, so that it is sharp from the first moment.
    var fully: URL? {
        didSet {
            guard fully != oldValue else { return }
            if let p = ready.first(where: { $0.url == oldValue }), p.url != newest { Task.detached(priority: .utility) { p.releaseFull() } }
            if let p = ready.first(where: { $0.url == fully }) { decode(p) }
        }
    }
    private var newest: URL?
    private func decode(_ p: Photo) { Task.detached(priority: .userInitiated) { _ = try? p.full() } }

    /// The photo, once it is open. `next` are opened afterwards, in this order.
    func photo(_ url: URL, then next: [URL] = []) async throws -> Photo {
        newest = url
        if let p = ready.first(where: { $0.url == url }) { store(p); want(next); return p }
        return try await withCheckedThrowingContinuation { c in
            waiting[url, default: []].append(c)
            want([url] + next)
        }
    }
    /// Replaces the list of photos to open.
    func want(_ urls: [URL]) {
        wanted = urls.filter { u in !running.contains(u) && !ready.contains { $0.url == u } }
        for u in Array(waiting.keys) where !running.contains(u) && !urls.contains(u) { answer(u, .failure(CancellationError())) }
        pump()
    }
    func forget(_ urls: Set<URL>) { ready.removeAll { urls.contains($0.url) } }
    /// The Mac is short of memory: only the photo on screen stays open. The others are opened again when their turn comes.
    func shrink() { wanted = []; ready.removeAll { $0.url != newest } }

    private func pump() {
        while running.count < atOnce, !wanted.isEmpty {
            let u = wanted.removeFirst()
            running.insert(u)
            Task {
                let room = room
                let r = await Task.detached(priority: .userInitiated) { Result {
                    let p = try Photo(url: u)
                    if room.width > 1 { _ = p.copy(for: min(room.width / p.size.width, room.height / p.size.height), exact: true) }
                    return p
                } }.value
                running.remove(u)
                if case .success(let p) = r { store(p) }
                answer(u, r)
                pump()
            }
        }
    }
    private func store(_ p: Photo) {
        if p.url == fully, !ready.contains(where: { $0 === p }) { decode(p) }
        ready.removeAll { $0.url == p.url }
        ready.append(p)
        guard ready.count > keep else { return }
        // Giving back the memory of a photo takes a moment too, so that also happens in the background.
        let old = Array(ready.prefix(ready.count - keep))
        ready.removeFirst(old.count)
        Task.detached(priority: .utility) { withExtendedLifetime(old) {} }
    }
    private func answer(_ u: URL, _ r: Result<Photo, Error>) { for c in waiting.removeValue(forKey: u) ?? [] { c.resume(with: r) } }
}
