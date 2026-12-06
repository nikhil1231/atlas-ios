import Combine
import Foundation

/// Read through the same authenticated adapter used by voice. Never infer success from acceptance.
@MainActor
final class PlatformStore: ObservableObject {
    @Published private(set) var items: [PlatformItem] = []
    @Published private(set) var day: PlatformDay?
    @Published private(set) var calendar: [CalendarEntry] = []
    @Published private(set) var dashboard: Dashboard?
    @Published private(set) var loading = false
    @Published private(set) var errors: [String: String] = [:]
    @Published private(set) var updatedAt: Date?
    /// Which sources ("Everything", "Calendar", "Dashboard") have loaded at least once: notifications are only planned from data that did.
    private(set) var loaded: Set<String> = []
    /// Item, pending-question or capture ID → the tracked request changing it (or "Sending…").
    @Published private(set) var pending: [String: String] = [:]
    /// Ticks shown before Atlas confirms them (item ID → done), so a tick crosses off at once. Undone if it fails.
    @Published private(set) var ticked: [String: Bool] = [:]
    /// Where a just-ticked row sits in its list (item ID → sorted as done). Lags `ticked` a moment, so the row is
    /// crossed off first and then glides to its place.
    @Published private(set) var placed: [String: Bool] = [:]
    /// Ticks: what was last sent to Atlas for an item, and the items with a send in flight.
    private var tickSent: [String: Bool] = [:]
    private var tickSending: Set<String> = []
    @Published private(set) var projects: [String: ProjectView] = [:]
    @Published private(set) var details: [String: PlatformItem] = [:]
    var onRefreshed: (() -> Void)?
    private var operationIDs: [String: UUID] = [:]
    private var generation = UUID()
    private var readSerial = 0
    private var verifiedAt: [String: Date] = [:]
    private var refreshing = false
    private var refreshAgain = false

    func reset() {
        generation = UUID(); readSerial += 1
        items = []; day = nil; calendar = []; dashboard = nil; errors = [:]; updatedAt = nil
        pending = [:]; ticked = [:]; placed = [:]; tickSent = [:]; tickSending = []; saved = [:]; operationIDs = [:]; loading = false; verifiedAt = [:]; projects = [:]; details = [:]; loaded = []
    }

    /// Coalesces: a refresh asked for while one is running runs once more afterwards.
    func refresh(api: AtlasAPI) async {
        guard api.credentials.isConfigured else { return }
        if refreshing { refreshAgain = true; return }
        refreshing = true
        defer { refreshing = false }
        repeat {
            refreshAgain = false
            await load(api: api)
        } while refreshAgain && !Task.isCancelled
        onRefreshed?()
    }

    private static let sources: [(key: String, source: String)] =
        [("Today", "items"), ("Dashboard", "dashboard"), ("Everything", "items"), ("Calendar", "calendar")]

    /// All four reads at once, applied together: the page changes in one go rather than a section at a time.
    private func load(api: AtlasAPI) async {
        let token = generation
        readSerial += 1
        let serial = readSerial
        loading = true
        defer { if token == generation && serial == readSerial { loading = false } }
        let tz = TimeZone.current.identifier
        let queries: [String: [String: Any]] = ["Today": ["scope": "today", "tz": tz], "Dashboard": ["tz": tz],
                                                "Everything": ["scope": "all", "tz": tz], "Calendar": ["tz": tz]]
        async let today = Self.attempt { try await api.read(source: "items", query: queries["Today"]!) }
        async let dashboard = Self.attempt { try await api.read(source: "dashboard", query: queries["Dashboard"]!) }
        async let everything = Self.attempt { try await api.read(source: "items", query: queries["Everything"]!) }
        async let calendar = Self.attempt { try await api.read(source: "calendar", query: queries["Calendar"]!) }
        let results: [String: Result<ReadSnapshot, Error>] =
            ["Today": await today, "Dashboard": await dashboard, "Everything": await everything, "Calendar": await calendar]
        guard token == generation, serial == readSerial, !Task.isCancelled else { return }
        var fresh: [String: JSONValue] = [:]
        for (key, _) in Self.sources {
            switch results[key]! {
            case .failure(let error):
                errors[key] = "\(key): \(error.localizedDescription)"
            case .success(let snapshot):
                guard let data = snapshot.data, snapshot.hasData else {
                    errors[key] = snapshot.refreshing ? "Loading \(key.lowercased()) from Atlas…" : "\(key) is unavailable. Pull to refresh."
                    continue
                }
                do {
                    try apply(key, data)
                    fresh[key] = data
                    loaded.insert(key)
                    verifiedAt[key] = snapshot.verifiedAt.flatMap(parseISODate)
                    errors[key] = snapshot.freshness == "fresh" && snapshot.error == nil ? nil
                        : key == "Calendar" && snapshot.error != nil ? snapshot.error
                        : "\(key) may be out of date. Pull to refresh."
                } catch {
                    errors[key] = "\(key): \(error.localizedDescription)"
                }
            }
        }
        updatedAt = verifiedAt.values.min()
        settleTicks()
        if !fresh.isEmpty, let scope = cacheScope {
            saved.merge(fresh) { _, new in new }
            let copy = saved
            Task.detached(priority: .utility) { PlatformCache.save(copy, scope: scope) }
        }
    }

    private static func attempt(_ read: () async throws -> ReadSnapshot) async -> Result<ReadSnapshot, Error> {
        do { return .success(try await read()) } catch { return .failure(error) }
    }

    private func apply(_ key: String, _ data: JSONValue) throws {
        switch key {
        case "Everything": items = try data.decode([PlatformItem].self)
        case "Today": day = try data.decode(PlatformDay.self)
        case "Calendar": calendar = try data.decode([CalendarEntry].self)
        case "Dashboard": dashboard = try data.decode(Dashboard.self)
        default: break
        }
    }

    /// Where the last good reads are kept between launches (the account's cache scope); nil keeps nothing.
    var cacheScope: String?
    private var saved: [String: JSONValue] = [:]

    /// Shows the last good reads from disk straight away, before Atlas answers. They don't count as loaded, so
    /// notifications still wait for a real read.
    func restore() {
        guard let scope = cacheScope, day == nil, let cached = PlatformCache.load(scope: scope) else { return }
        saved = cached
        for (key, data) in cached { try? apply(key, data) }
    }

    func loadProject(_ id: String, api: AtlasAPI) async {
        let token = generation
        do {
            let snapshot = try await api.read(source: "project", query: ["project_id": id, "tz": TimeZone.current.identifier])
            guard token == generation, let data = snapshot.data else { return }
            projects[id] = try data.decode(ProjectView.self)
            errors["Project"] = nil
        } catch {
            guard token == generation else { return }
            errors["Project"] = "Couldn’t load the project. \(error.localizedDescription)"
        }
    }

    func loadDetail(_ id: String, api: AtlasAPI) async {
        let token = generation
        guard let data = try? await api.read(source: "item", query: ["item_id": id]).data,
              token == generation, let item = try? data.decode(PlatformItem.self) else { return }
        details[id] = item
    }

    /// The freshest copy of an item from any source.
    func item(_ id: String) -> PlatformItem? {
        details[id] ?? items.first { $0.id == id } ?? dashboard?.people.first { $0.id == id }
            ?? dashboard?.projects.first { $0.id == id } ?? dashboard?.focus.first { $0.id == id }
            ?? day?.tasks.first { $0.id == id }
    }

    func update(_ item: PlatformItem, fields: [String: Any], api: AtlasAPI) async -> TrackedRequest? {
        await perform("items.update", input: fields.merging(["item_id": item.id]) { a, _ in a }, key: item.id, api: api)
    }

    /// A typed change. `key` is what it's about (shown as pending there until it finishes).
    /// An uncertain failure keeps its submission ID, so retrying the same change can't apply it twice.
    func perform(_ handler: String, input: [String: Any], key: String, api: AtlasAPI) async -> TrackedRequest? {
        if handler == "items.update", input.count == 2, input["item_id"] as? String == key,
           let status = input["status"] as? String, status == "done" || status == "active" {
            return await tick(key, done: status == "done", api: api)
        }
        guard pending[key] == nil else { return nil }
        let token = generation
        let body = (try? JSONSerialization.data(withJSONObject: input, options: .sortedKeys)) ?? Data()
        let signature = handler + key + String(decoding: body, as: UTF8.self)
        let id = operationIDs[signature] ?? UUID()
        operationIDs[signature] = id
        pending[key] = "Sending…"
        do {
            let request = try await api.operation(handler: handler, input: input, id: id)
            guard token == generation else { return nil }
            pending[key] = request.id
            errors["Action"] = nil
            return request
        } catch {
            guard token == generation else { return nil }
            pending[key] = nil
            errors["Action"] = "Couldn’t confirm the change. Retry the same action safely. \(error.localizedDescription)"
            return nil
        }
    }

    func reconcile(_ requests: [TrackedRequest]) -> Bool {
        var changed = false
        for (key, requestID) in pending {
            if let request = requests.first(where: { $0.id == requestID }), !request.isActive {
                pending[key] = nil
                operationIDs = operationIDs.filter { $0.value.uuidString.caseInsensitiveCompare(requestID) != .orderedSame }
                if request.status != "completed" || request.phase == "partial" {
                    errors["Action"] = request.summary.isEmpty ? request.statusLabel : request.summary
                    if tickSent[key] != nil { ticked[key] = nil; placed[key] = nil; tickSent[key] = nil }
                }
                changed = true
            }
        }
        return changed
    }

    func clearActionError() { errors["Action"] = nil }

    /// Whether to show an item as done: the tick just made, else what Atlas says.
    func isDone(_ item: PlatformItem) -> Bool { ticked[item.id] ?? item.isDone }
    /// Whether to sort an item with the done ones.
    func sortsAsDone(_ item: PlatformItem) -> Bool { placed[item.id] ?? item.isDone }

    /// Undone items first, then done ones, each in Atlas's order, with just-made ticks in their new place.
    func ordered(_ items: [PlatformItem]) -> [PlatformItem] {
        items.filter { !sortsAsDone($0) } + items.filter { sortsAsDone($0) }
    }

    /// The tap itself: crosses off (or back) at once. The row moves to its place a moment later (`place`).
    func showTick(_ id: String, done: Bool) {
        ticked[id] = done
    }
    func place(_ id: String) {
        guard let done = ticked[id] else { return }
        placed[id] = done
    }

    /// Sends a tick to Atlas. Taps on the same item while one is on its way don't wait or get dropped: when it's back,
    /// whatever the latest tap wants is sent next (nothing, if it's back where Atlas has it). A tick is the same
    /// change however often it's repeated, so each send can have a new ID.
    private func tick(_ id: String, done: Bool, api: AtlasAPI) async -> TrackedRequest? {
        ticked[id] = done
        guard !tickSending.contains(id) else { return nil }
        tickSending.insert(id)
        defer { tickSending.remove(id) }
        let token = generation
        var last: TrackedRequest?
        while let want = ticked[id], want != (tickSent[id] ?? item(id)?.isDone ?? !want) {
            pending[id] = pending[id] ?? "Sending…"
            do {
                let request = try await api.operation(handler: "items.update",
                                                      input: ["item_id": id, "status": want ? "done" : "active"], id: UUID())
                guard token == generation else { return nil }
                tickSent[id] = want
                pending[id] = request.id
                errors["Action"] = nil
                last = request
            } catch {
                guard token == generation else { return nil }
                // Back to what Atlas last accepted for it.
                if let sent = tickSent[id] { ticked[id] = sent; placed[id] = sent } else { ticked[id] = nil; placed[id] = nil }
                if pending[id] == "Sending…" { pending[id] = nil }
                errors["Action"] = "Couldn’t tick that off. \(error.localizedDescription)"
                return nil
            }
        }
        return last
    }

    /// A tick is dropped once Atlas has finished with it and a read shows the same thing (or no longer has the item).
    private func settleTicks() {
        for (id, done) in ticked where pending[id] == nil && !tickSending.contains(id) {
            let read = items.first { $0.id == id } ?? day?.tasks.first { $0.id == id }
            if let read, read.isDone != done { continue }
            ticked[id] = nil; placed[id] = nil; tickSent[id] = nil
        }
    }

    /// A note that clears itself on the next good read (stale or still loading), rather than a failure to show.
    static func isPassing(_ message: String) -> Bool {
        message.hasSuffix("may be out of date. Pull to refresh.") || message.hasPrefix("Loading ")
    }
}
