/// Riferimento debole passabile ai thread in background (per i messaggi di avanzamento).
final class WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}
