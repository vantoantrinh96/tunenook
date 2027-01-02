import CoreBindings

enum FocusStats {
    /// A streak earns one freeze every `freezeEvery` met days, holding at most `maxFreezes`.
    static let freezeEvery = Int(CoreBindings.freezeEvery())
    static let maxFreezes = Int(CoreBindings.maxFreezes())
}
