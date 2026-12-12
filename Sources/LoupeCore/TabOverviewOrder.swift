package enum TabOverviewOrder {
    /// A stable partition of the current native order. Pins belonging to other groups are ignored.
    package static func grouped(_ ids: [Int], pinned: Set<Int>) -> [Int] {
        ids.filter { pinned.contains($0) } + ids.filter { !pinned.contains($0) }
    }

    /// A drop uses a gap in the original order, including the gap after the last tab.
    package static func moving(_ id: Int, toGap gap: Int, in ids: [Int], pinned: Set<Int>) -> [Int]? {
        guard let source = ids.firstIndex(of: id), (0...ids.count).contains(gap),
              gap != source, gap != source + 1 else { return nil }
        let destination = gap > source ? gap - 1 : gap
        guard pinned.contains(id) == pinned.contains(ids[destination]) else { return nil }
        var moved = ids
        moved.remove(at: source)
        moved.insert(id, at: destination)
        return moved
    }
}
