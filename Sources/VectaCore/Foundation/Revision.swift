import Synchronization

/// Process-wide monotonically increasing revision numbers. Every node mutation stamps the node with a fresh
/// value, so caches (GPU geometry, bounds, thumbnails) can tell exactly what changed by comparing numbers.
public enum Revision {
    private static let counter = Atomic<UInt64>(1)
    public static func next() -> UInt64 { counter.add(1, ordering: .relaxed).newValue }
}
