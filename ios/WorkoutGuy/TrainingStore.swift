import WorkoutDomain
import WorkoutStore
import WorkoutSync

/// Where TrainingModel's reads and edits go. Signed out, straight to the
/// local store as before. Signed in, only through AccountService under one
/// ScopeToken: a reply that lands after the grant changed is withheld, and the
/// caller sees StoreError.wrongSpace, the same as any shown-space change.
///
/// Never cached across scopes: TrainingModel makes a new one for every
/// grant, so `model.store === store` after an await means the same grant.
final class TrainingStore: Sendable {
    private enum Route: Sendable {
        case local(WorkoutStore)
        case account(AccountService, ScopeToken)
    }

    private let route: Route

    init(local store: WorkoutStore) { route = .local(store) }
    init(account service: AccountService, scope: ScopeToken) { route = .account(service, scope) }

    var isLocal: Bool {
        if case .local = route { return true }
        return false
    }

    var scope: ScopeToken? {
        if case .account(_, let scope) = route { return scope }
        return nil
    }

    @discardableResult
    func command<T: Sendable>(in space: ShownSpace,
                              _ body: @Sendable (borrowing StoreCommand) throws -> T) async throws -> T {
        switch route {
        case .local(let store):
            return try await store.command(in: space, body)
        case .account(let service, let scope):
            // ShownSpace equality includes the owner and generation.
            guard scope.shown == space else { throw StoreError.wrongSpace }
            do {
                return try await service.perform(in: scope, body)
            } catch is AccountError {
                // Every grant problem looks like a shown-space change to
                // training. AccountModel reports the account-level reason.
                // Feature errors from the body keep their type.
                throw StoreError.wrongSpace
            }
        }
    }
}
