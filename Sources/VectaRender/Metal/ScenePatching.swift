import CoreGraphics
import VectaCore

extension SceneBuilder {
    /// A sparse drag can touch every segment. Split each affected flat batch into immutable ranges
    /// between edited siblings, then interleave their replacements in the original paint order.
    /// Keep the ordinary builder for dense edits, structural changes and compositing boundaries.
    func patch(_ old: Segment, start: Int, previous: [Node], current: [Node], context: BuildContext) -> Segment? {
        let base = old.patch?.base ?? old
        guard base.nested == nil, base.count >= 128, !base.summary.usesChains, context.chain == 0,
              context.included, !request.outlineMode else { return nil }
        let limit = min(32, base.count / 16)
        let original = old.patch?.revisions ?? [:]
        var edits: [Int: UInt64] = [:]
        var runs: [NodeID: Int] = [:]
        runs.reserveCapacity(base.count)
        var ordered: [Int] = []
        for i in 0..<base.count {
            let node = current[start + i], prior = previous[start + i]
            guard node.id == prior.id, !node.isGroup, !prior.isGroup else { return nil }
            let revision = original[i] ?? prior.revision
            if node.revision != revision || request.live[node.id] != nil {
                edits[i] = revision
                if edits.count > limit { return nil }
                ordered.append(i)
                runs[node.id] = -1
            } else {
                runs[node.id] = ordered.count
            }
        }
        // Escape and undo can restore the entire original segment, including its low draw count.
        if edits.isEmpty { return base }

        // A level may cross several cuts. Keep its original order within every unchanged interval.
        // Fragmented spatial chunks fall back rather than generating unbounded draw calls.
        var intervals = [[SceneOp]](repeating: [], count: ordered.count + 1)
        var summary = OpsSummary()
        summary.gpuBytes = base.summary.gpuBytes
        for op in base.ops {
            guard case .paths(let chunk, 0, let depth) = op, !chunk.members.isEmpty else { return nil }
            var i = 0
            while i < chunk.members.count {
                guard let run = runs[chunk.members[i].id] else { return nil }
                let first = i
                repeat { i += 1 } while i < chunk.members.count && runs[chunk.members[i].id] == run
                if run < 0 { continue }
                guard summary.chunks < 192 else { return nil }
                let view = chunk.view(first..<i)
                intervals[run].append(.paths(view, slot: 0, depth: depth))
                summary.items += view.itemCount
                summary.chunks += 1
                summary.nodes += view.nodeCount
                summary.points += view.pointCount
                summary.bounds = summary.bounds.unionIgnoringNull(view.bounds)
                summary.slots.insert(0)
            }
        }

        let batch = SegmentBatch(builder: self)
        for i in ordered {
            var p = SegmentBatch.Pending()
            let first = batch.requestCount
            visit(current[start + i], chain: 0, depth: context.depth, dim: context.dim, included: true,
                  into: &p.drafts, batch: batch, usesChains: &p.usesChains)
            p.requests = first..<batch.requestCount
            p.count = 1
            batch.pending.append(p)
        }
        batch.resolveGeometry()
        var ops = intervals[0]
        var shapes: [FlatShape] = []
        for (i, pending) in batch.pending.enumerated() {
            let segment = batch.makeSegment(pending)
            ops.append(contentsOf: segment.ops)
            ops.append(contentsOf: intervals[i + 1])
            summary.add(segment.summary)
            shapes.append(contentsOf: segment.shapes)
        }
        summary.segments = 1
        return Segment(kind: .leaves, count: base.count, ops: ops, summary: summary,
                       shapes: shapes, patch: (base, edits))
    }
}

private extension PathChunk {
    /// Fan indices are absolute within the original buffer. Offset the draw's vertex ID, and bind
    /// the matching cover records at their byte offset so both ordinary and proof paints stay aligned.
    func view(_ range: Range<Int>) -> PathChunk {
        if range == members.indices { return self }
        let start = range.lowerBound == 0 ? 0 : Int(members[range.lowerBound - 1].pointEnd)
        let end = Int(members[range.upperBound - 1].pointEnd)
        var nodes = 0, triangles = 0
        for member in members[range] {
            if member.primary { nodes += 1 }
            triangles += Int(member.triangles)
        }
        return PathChunk(buffer: buffer, pointCount: end - start,
                         coverOffset: coverOffset + range.lowerBound * MemoryLayout<CoverItem>.stride,
                         itemCount: range.count, origin: origin, bounds: bounds, rule: rule,
                         programmable: programmable, triangles: triangles, nodeCount: nodes,
                         leases: leases, firstPoint: start)
    }
}
