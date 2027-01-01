import Foundation
import Observation
import WorkoutDomain
import WorkoutStore
import WorkoutSync

/// The coaching screens' state over one CoachingCoordinator (#122).
///
/// Holds what is on screen only: client cards and shared readings live
/// here in memory and are never written to the store, logs or exports.
/// Everything is dropped when the account changes, when the shown space
/// changes and after a stale reply. Without a coordinator (a build without
/// account settings, such as Debug) or a signed-in session there is nothing
/// to show but how to get it.
@MainActor @Observable
final class CoachingModel {
    enum CardOrder: String, CaseIterable, Identifiable {
        case attention, quiet, name
        var id: String { rawValue }
        var title: String {
            switch self {
            case .attention: "needs attention"
            case .quiet: "quietest"
            case .name: "name"
            }
        }
    }

    enum Access {
        /// This build has no provider.
        case unsupported
        case signedOut
        case ready
    }

    private(set) var access: Access
    /// The pushed screen (AccountCoaching), so a lost session can close it.
    var presented = false
    /// The first load failed and there is nothing to show.
    private(set) var loadFailed = false
    private(set) var state: CoachingState?
    private(set) var cards: [ClientCard] = []
    private(set) var loadingCards = false
    private(set) var busy = false
    /// The client whose card was tapped, while their space opens.
    private(set) var opening: String?
    private(set) var thisWeek: (week: String, row: RecordValue?)?
    private(set) var departure: DepartureReview?
    /// A confirmed leave or delete that is running.
    private(set) var departing: CoachingDeparture?
    var order: CardOrder = .attention
    /// Shown in an alert. Messages carry no record text or address.
    var problem: CoachingError?
    /// A one-line confirmation, such as "invite code renewed".
    var notice: String?

    /// The account's list of spaces changed here. The app then syncs, which
    /// updates its switcher and settles a space that is gone.
    @ObservationIgnored var onSpacesChanged: (() -> Void)?
    /// A client was opened from their card. The app closes this screen and
    /// lands on their Workout tab. The offline host has nowhere to land.
    @ObservationIgnored var onOpened: ((CoachingSpace) -> Void)?
    /// A leave or delete starts or ends here, so the app root doesn't also announce it.
    @ObservationIgnored var onDeparting: ((Bool) -> Void)?
    @ObservationIgnored private var coordinator: CoachingCoordinator?
    /// `show` is changing the session itself and refreshes when it is done.
    @ObservationIgnored private var showing = false
    /// A departure just ended. The scope it opened must not clear what it said.
    @ObservationIgnored private var departed = false
    @ObservationIgnored private let rules: ClientOverviewRules
    /// The coordinator's clock: fixed in DEBUG scenarios so captures are stable.
    @ObservationIgnored let now: @Sendable () -> Int64
    @ObservationIgnored private var account: String?
    @ObservationIgnored private var overviewTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(coordinator: CoachingCoordinator?, calendar: Calendar = .current,
         now: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.coordinator = coordinator
        access = coordinator == nil ? .unsupported : .ready
        rules = ClientOverviewRules(calendar: calendar)
        self.now = now
    }

    var available: Bool { access == .ready }

    /// The app follows its account session: a new scope drops everything
    /// shown, and an ended one closes the screen. `coordinator` is nil until
    /// the account service exists.
    func follow(_ coordinator: CoachingCoordinator?, ready: Bool) async {
        self.coordinator = coordinator
        access = coordinator == nil ? .unsupported : ready ? .ready : .signedOut
        if !ready { presented = false }
        guard !(ready && showing) else { return }
        clear()
        state = nil
        if !(ready && departed) {
            problem = nil
            notice = nil
        }
        departed = false
        loadFailed = false
        await coordinator?.invalidate()
        if ready && presented { await refresh() }
    }

    /// "today", "3 days ago", "Nov 2, 2026" (web sinceLabel).
    func since(_ day: Int64) -> String { rules.sinceLabel(day, now: now()) }

    var sortedCards: [ClientCard] {
        switch order {
        case .name: cards
        case .quiet: ClientOverviewRules.sortQuietest(cards, name: { $0.space.name }, summary: Self.counted)
        case .attention: ClientOverviewRules.sortNeedsAttention(cards, name: { $0.space.name }, summary: Self.counted)
        }
    }

    /// A client who hasn't joined has no training to sort by (web `counted`).
    private static func counted(_ card: ClientCard) -> ClientSummary? {
        card.space.awaitingClient ? nil : card.summary
    }

    // MARK: Plumbing

    /// Drops everything shown. Results still in flight are discarded by generation.
    private func clear() {
        overviewTask?.cancel()
        overviewTask = nil
        generation += 1
        cards = []
        loadingCards = false
        thisWeek = nil
        departure = nil
    }

    private func accept(_ new: CoachingState) {
        if account != new.account || state?.shown?.id != new.shown?.id { clear() }
        account = new.account
        state = new
        loadFailed = false
        if new.lostShown { onSpacesChanged?() }
    }

    private func run<T: Sendable>(_ body: @Sendable (CoachingCoordinator) async throws -> T) async -> T? {
        guard let coordinator else {
            problem = .unavailable
            return nil
        }
        busy = true
        defer { busy = false }
        do {
            return try await body(coordinator)
        } catch let error as CoachingError {
            switch error {
            case .stale:
                // Something changed underneath. Show the fresh state, not the old answer.
                clear()
                if let fresh = try? await coordinator.refresh() { accept(fresh) }
            case .locked:
                clear()
                state = nil
                problem = error
            default:
                problem = error
            }
            return nil
        } catch is CancellationError {
            return nil
        } catch {
            problem = .unavailable
            return nil
        }
    }

    // MARK: Spaces

    func refresh() async {
        // Without an account the screen only says how to get one.
        guard available else { return }
        guard let fresh = await run({ try await $0.refresh() }) else {
            loadFailed = state == nil
            return
        }
        accept(fresh)
        if fresh.shown?.isTrainerSpace == true { await loadThisWeek() }
    }

    func choose(_ type: AccountType) async {
        guard await run({ try await $0.chooseAccountType(type) }) != nil else { return }
        await refresh()
    }

    func show(_ space: CoachingSpace) async {
        await settle(moved: await move(to: space))
    }

    /// Opens a client from their card, the way the switcher does: unsent
    /// changes go up first, or it stays here and says why.
    func open(_ space: CoachingSpace) async {
        guard opening == nil, !busy else { return }
        opening = space.id
        defer { opening = nil }
        let shown = state?.shown?.id.utf8.elementsEqual(space.id.utf8) ?? false
        let moved = shown ? true : await move(to: space)
        guard moved, let onOpened else {
            await settle(moved: moved)
            // A change underneath is refused without a message of its own.
            if !moved, access == .ready, problem == nil { problem = .stale }
            return
        }
        // Nothing of the old space may show if this screen opens again.
        clear()
        state = nil
        presented = false
        onOpened(space)
    }

    private func move(to space: CoachingSpace) async -> Bool {
        showing = true
        defer { showing = false }
        return await run({ try await $0.show(space.id) }) != nil
    }

    private func settle(moved: Bool) async {
        // The cards are from before the switch, or before its refusal. Read them again.
        clear()
        let refused = problem
        await refresh()
        if !moved, problem == nil { problem = refused }
    }

    @discardableResult
    func addClient(named name: String) async -> CoachingSpace? {
        guard let space = await run({ try await $0.addClient(named: name) }) else { return nil }
        onSpacesChanged?()
        await refresh()
        return space
    }

    @discardableResult
    func join(code: String) async -> CoachingSpace? {
        guard let space = await run({ try await $0.join(code: code) }) else { return nil }
        onSpacesChanged?()
        await refresh()
        return space
    }

    func renewCode(_ space: CoachingSpace) async {
        guard await run({ try await $0.newInviteCode(for: space.id) }) != nil else { return }
        notice = "new invite code made. the old one no longer works."
        await refresh()
    }

    func removeClient(_ space: CoachingSpace) async {
        guard await run({ try await $0.removeClient(space.id, confirmed: true) }) != nil else { return }
        notice = "\(space.name) can no longer see this space."
        onSpacesChanged?()
        await refresh()
        await loadOverview()
    }

    // MARK: Trainer overview

    func loadOverview() async {
        guard let coordinator, state?.accountType == .trainer else { return }
        overviewTask?.cancel()
        generation += 1
        let mine = generation
        cards = []
        loadingCards = true
        let task = Task {
            do {
                let all = try await coordinator.overview { [weak self] card in
                    await self?.arrived(card, mine)
                }
                finished(all, mine)
            } catch {
                failed(error, mine)
            }
        }
        overviewTask = task
        await task.value
    }

    private func arrived(_ card: ClientCard, _ mine: Int) {
        guard mine == generation else { return }
        if let i = cards.firstIndex(where: { $0.id == card.id }) { cards[i] = card } else { cards.append(card) }
    }

    private func failed(_ error: Error, _ mine: Int) {
        guard mine == generation else { return }
        loadingCards = false
        if let error = error as? CoachingError, error != .stale { problem = error }
    }

    private func finished(_ all: [ClientCard], _ mine: Int) {
        guard mine == generation else { return }
        cards = all
        loadingCards = false
    }

    // MARK: Assigning

    func assignablePrograms() async -> [(id: RecordKey, name: String)] {
        await run({ try await $0.assignablePrograms() }) ?? []
    }

    func assignableClients() async -> [CoachingSpace] {
        await run({ try await $0.assignableClients() }) ?? []
    }

    func schedule(of client: String) async -> ProgramSchedule? {
        await run({ try await $0.clientSchedule(client) })
    }

    func assign(_ program: RecordKey, to clients: [String], name: String, keepWeights: Bool,
                mode: AssignMode) async -> AssignResult? {
        await run({ try await $0.assign(program, to: clients, name: name, keepWeights: keepWeights, mode: mode) })
    }

    // MARK: Client side

    func loadThisWeek() async {
        let mine = generation
        guard let week = await run({ try await $0.thisWeek() }), mine == generation else { return }
        thisWeek = week
    }

    func saveCheckIn(_ values: CheckInValues) async -> Bool {
        guard let week = thisWeek?.week else { return false }
        guard await run({ try await $0.saveCheckIn(values, week: week) }) != nil else { return false }
        await loadThisWeek()
        await sendSaved()
        return true
    }

    /// Applies at once, then says what changed (web toast).
    func setBodyShare(_ on: Bool) async {
        guard let fresh = await run({ try await $0.setBodyShare(on) }) else { return }
        accept(fresh)
        if let space = fresh.shown { notice = CoachingCopy.bodyShare(space, on: on) }
    }

    func setCheckInShare(_ on: Bool) async {
        guard let fresh = await run({ try await $0.setCheckInShare(on) }) else { return }
        accept(fresh)
        if let space = fresh.shown { notice = CoachingCopy.checkInShare(space, on: on) }
    }

    // MARK: Notes

    /// Read behind a workout, so a failure shows nothing. The grant can
    /// change once on the way.
    func thread(exercise: RecordKey, week: Int) async -> NoteThread? {
        guard let coordinator else { return nil }
        for _ in 0..<2 {
            do { return try await coordinator.noteThread(exercise: exercise, week: week) }
            catch CoachingError.stale { continue }
            catch { return nil }
        }
        return nil
    }

    /// The edit is already saved on this iPhone. Offline, the next sync sends it.
    private func sendSaved() async {
        let before = problem
        _ = await run({ try await $0.syncNow() })
        if problem == .offline { problem = before }
    }

    func reply(_ text: String, exercise: RecordKey, week: Int) async -> Bool {
        guard await run({ try await $0.saveReply(text, exercise: exercise, week: week) }) != nil else { return false }
        await sendSaved()
        return true
    }

    func syncNow() async {
        _ = await run({ try await $0.syncNow() })
    }

    // MARK: Leaving and deleting

    func review(_ action: CoachingDeparture) async {
        departure = await run({ try await $0.review(action) })
    }

    func cancelDeparture() { departure = nil }

    /// After the person confirmed the reviewed message. Unsent edits go up
    /// first when leaving, and nothing happens if they can't.
    func depart() async {
        guard let review = departure else { return }
        departure = nil
        departing = review.action
        showing = true
        onDeparting?(true)
        let done: Void? = await run({ try await $0.depart(review, confirmed: true) })
        let failure = problem
        // No answer yet: the account is closed and its own screen says so.
        guard failure != .departureUnconfirmed else {
            problem = nil
            finishDeparting()
            return
        }
        departed = true
        clear()
        if done != nil {
            notice = review.action == .leave ? "you left \(review.space.counterpart)." : "\(review.space.name)'s space was deleted."
        }
        await refresh()
        if done == nil {
            // Something replaced the reviewed space before anything was sent.
            problem = failure ?? .departureRefused
        } else if problem == .locked {
            // No space is left to show coaching in. The app root says it worked.
            problem = nil
        }
        finishDeparting()
    }

    private func finishDeparting() {
        showing = false
        departing = nil
        onDeparting?(false)
    }
}
