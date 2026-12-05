import Swinject

/// Builds the resolver for Trio's dependency container.
///
/// Swinject passes the container it is resolving from into every factory closure and `initCompleted` handler,
/// and many services keep that resolver and resolve from it later, on whatever thread they run on
/// (`BaseRouter`, `Injectable` types, state models and the views they create). Locking only the resolver that
/// `TrioApp` hands out therefore left every stored resolver unlocked, and two threads could update the
/// container's resolution depth and object graph at the same time.
///
/// `Container.synchronize()` closes that gap: the synchronized view takes Swinject's own recursive lock for every
/// resolve and passes itself, not the unlocked container, to factories. Every resolver that escapes into a service
/// is the same locked view, so all resolutions share one lock, and re-entrant resolution from inside a factory on
/// the same thread works because the lock is recursive.
enum TrioResolver {
    /// Registers `assemblies` into a new container and returns its synchronized view.
    ///
    /// Resolve only through the returned resolver; the underlying container is not kept anywhere else.
    static func make(_ assemblies: [Assembly], defaultObjectScope: ObjectScope = .container) -> Resolver {
        let container = Container(defaultObjectScope: defaultObjectScope)
        // The assembler is only needed to run the assemblies; the synchronized view keeps the container alive.
        _ = Assembler(assemblies, container: container)
        return container.synchronize()
    }
}
