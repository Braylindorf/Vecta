import Foundation
import Testing
import VectaCore
@testable import VectaRender

@Suite struct GeometryEvictionTests {
    private func key(_ i: Int) -> GeometryStore.Key {
        .init(id: NodeID(raw: UInt64(i)), revision: 1, bucket: 0, part: 0)
    }

    private func shape() throws -> FlatShape {
        try #require(FlatShape([Polyline(points: [.zero, CGPoint(x: 4, y: 0), CGPoint(x: 1, y: 3)], isClosed: true)]))
    }

    private func age(_ store: GeometryStore) {
        for _ in 0..<3 {
            store.requestEviction()
            store.beginGeneration()
        }
    }

    @Test func aSuspendedWorkerDoesNotBlockBuildsOrEvictNewerEntries() throws {
        let worker = DispatchQueue(label: "Geometry eviction test")
        let store = GeometryStore(evictionQueue: worker)
        let retained = try shape()
        store.insert((0..<4096).map { (key($0), nil) })
        store.insert([(key(0), retained), (key(1), try shape())])
        let replacement = try shape()
        worker.suspend()
        age(store)
        #expect(store.count == 4096)
        // Queue a newer pass and refresh an old negative result while the first pass is pending.
        store.insert([(key(2), nil)])
        age(store)
        _ = store.lookup([key(3)])
        store.insert([(key(4), replacement), (key(4096), nil)])
        worker.resume()
        worker.sync {}
        #expect(store.count == 4)
        #expect(store.shapeBytes == retained.byteSize + replacement.byteSize)
        let hits = store.lookup([key(0), key(1), key(2), key(3), key(4), key(4096)])
        guard case .found(let kept) = hits[0], case .missing = hits[1], case .missing = hits[2],
              case .found(nil) = hits[3], case .found(let fresh) = hits[4], case .found(nil) = hits[5] else {
            Issue.record("Eviction discarded retained or recently used geometry, or kept stale geometry")
            return
        }
        #expect(kept === retained && fresh === replacement)
    }

    @Test func clearingWhileEvictionIsQueuedPreservesNewContents() throws {
        let worker = DispatchQueue(label: "Geometry eviction reset test")
        let store = GeometryStore(evictionQueue: worker)
        store.insert((0..<1024).map { (key($0), nil) })
        worker.suspend()
        age(store)
        store.removeAll()
        store.insert([(key(2), nil)])
        worker.resume()
        worker.sync {}
        #expect(store.count == 1)
        #expect(store.shapeBytes == 0)
        age(store)
        worker.sync {}
        #expect(store.count == 0)
    }
}
