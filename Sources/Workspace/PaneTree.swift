import Foundation

/// What the layout model needs from a terminal. The app's surface view
/// conforms; tests use a stand-in.
protocol PaneLeaf: AnyObject {
    var id: UUID { get }
    var title: String { get }
    var workingDirectory: String? { get }
    var needsConfirmQuit: Bool { get }
}

enum SplitAxis: String, Codable {
    /// Panes side by side.
    case horizontal
    /// Panes stacked.
    case vertical
}

enum SplitDirection {
    case right, left, down, up
}

enum PaneNavigation {
    case previous, next, up, left, down, right
}

enum ResizeDirection {
    case up, down, left, right
}

/// A node in a tab's split layout: either one terminal, or two child panes
/// divided along an axis.
final class PaneNode<Leaf: PaneLeaf> {
    enum Content {
        case leaf(Leaf)
        case split(axis: SplitAxis, first: PaneNode, second: PaneNode)
    }

    private(set) var content: Content
    /// The first child's share of the room, kept clear of the edges so
    /// neither pane disappears.
    private(set) var ratio: CGFloat
    fileprivate(set) weak var parent: PaneNode?
    /// Set on a tree's root only; a ratio set anywhere below reports here.
    fileprivate var reportLayoutChange: (() -> Void)?

    static var ratios: ClosedRange<CGFloat> { 0.05...0.95 }

    static func clamped(_ ratio: CGFloat) -> CGFloat {
        ratio.isFinite ? min(max(ratio, ratios.lowerBound), ratios.upperBound) : 0.5
    }

    init(leaf: Leaf) {
        content = .leaf(leaf)
        ratio = 0.5
    }

    init(axis: SplitAxis, first: PaneNode, second: PaneNode, ratio: CGFloat) {
        content = .split(axis: axis, first: first, second: second)
        self.ratio = Self.clamped(ratio)
        first.parent = self
        second.parent = self
    }

    var leaf: Leaf? {
        guard case .leaf(let leaf) = content else { return nil }
        return leaf
    }

    var axis: SplitAxis? {
        guard case .split(let axis, _, _) = content else { return nil }
        return axis
    }

    var children: (first: PaneNode, second: PaneNode)? {
        guard case .split(_, let first, let second) = content else { return nil }
        return (first, second)
    }

    /// A divider moved. Reported as a layout change, which is saved but
    /// redraws nothing else.
    func setRatio(_ value: CGFloat) {
        let clamped = Self.clamped(value)
        guard clamped != ratio else { return }
        ratio = clamped
        var root = self
        while let parent = root.parent { root = parent }
        root.reportLayoutChange?()
    }

    /// For changes the tree reports as a whole.
    fileprivate func resetRatio() {
        ratio = 0.5
    }

    /// Takes the place of what `content` held, as when a pane is split or
    /// takes over its removed sibling's place.
    fileprivate func replace(with content: Content, ratio: CGFloat) {
        self.content = content
        self.ratio = Self.clamped(ratio)
        if let (first, second) = children {
            first.parent = self
            second.parent = self
        }
    }

    var leaves: [Leaf] {
        var result: [Leaf] = []
        appendLeaves(to: &result)
        return result
    }

    private func appendLeaves(to result: inout [Leaf]) {
        switch content {
        case .leaf(let leaf):
            result.append(leaf)
        case .split(_, let first, let second):
            first.appendLeaves(to: &result)
            second.appendLeaves(to: &result)
        }
    }

    func node(for leaf: Leaf) -> PaneNode? {
        switch content {
        case .leaf(let own): own === leaf ? self : nil
        case .split(_, let first, let second): first.node(for: leaf) ?? second.node(for: leaf)
        }
    }
}

/// The split layout of one tab. `version` changes on every structural edit so
/// views know when to rebuild.
final class PaneTreeModel<Leaf: PaneLeaf> {
    let root: PaneNode<Leaf>
    private(set) var version = 0
    /// The pane filling the whole tab while the others are hidden. Any change
    /// to the layout clears it.
    private(set) var zoomed: Leaf?
    /// After each change to the panes or the zoom.
    var onChange: (() -> Void)?
    /// After a divider moves.
    var onLayoutChange: (() -> Void)?

    convenience init(leaf: Leaf) {
        self.init(root: PaneNode(leaf: leaf))
    }

    init(root: PaneNode<Leaf>) {
        self.root = root
        root.reportLayoutChange = { [weak self] in self?.onLayoutChange?() }
    }

    private func changed() {
        version += 1
        onChange?()
    }

    var leaves: [Leaf] {
        root.leaves
    }

    func contains(_ leaf: Leaf) -> Bool {
        root.node(for: leaf) != nil
    }

    func node(for leaf: Leaf) -> PaneNode<Leaf>? {
        root.node(for: leaf)
    }

    func split(_ leaf: Leaf, direction: SplitDirection, with newLeaf: Leaf) {
        guard let node = root.node(for: leaf) else { return }
        let existing = PaneNode(leaf: leaf)
        let added = PaneNode(leaf: newLeaf)
        let content: PaneNode<Leaf>.Content =
            switch direction {
            case .right: .split(axis: .horizontal, first: existing, second: added)
            case .left: .split(axis: .horizontal, first: added, second: existing)
            case .down: .split(axis: .vertical, first: existing, second: added)
            case .up: .split(axis: .vertical, first: added, second: existing)
            }
        node.replace(with: content, ratio: 0.5)
        zoomed = nil
        changed()
    }

    /// Removes a terminal from the layout. Returns the terminal that should take
    /// focus next, or nil when the removed one was the last.
    func remove(_ leaf: Leaf) -> Leaf? {
        guard let node = root.node(for: leaf), let parent = node.parent, let (first, second) = parent.children else { return nil }
        let sibling = node === first ? second : first
        parent.replace(with: sibling.content, ratio: sibling.ratio)
        node.parent = nil
        sibling.parent = nil
        zoomed = nil
        changed()
        return parent.leaves.first
    }

    /// Zooms the pane, or unzooms it when it is the zoomed one. A tab without
    /// splits has nothing to zoom.
    func toggleZoom(_ leaf: Leaf) {
        if zoomed === leaf {
            zoomed = nil
        } else {
            guard root.leaf == nil, contains(leaf) else { return }
            zoomed = leaf
        }
        changed()
    }

    func unzoom() {
        guard zoomed != nil else { return }
        zoomed = nil
        changed()
    }

    func equalize() {
        var different = zoomed != nil
        func visit(_ node: PaneNode<Leaf>) {
            guard let (first, second) = node.children else { return }
            different = different || node.ratio != 0.5
            node.resetRatio()
            visit(first)
            visit(second)
        }
        visit(root)
        guard different else { return }
        zoomed = nil
        changed()
    }

    /// Where each terminal sits in the unit square, with y pointing up: in a
    /// side-by-side split the first pane is on the left, and in a stacked
    /// one it is on top. Zoom doesn't change the geometry.
    /// How far apart two edges of `frames()` may be and still meet.
    static var tolerance: CGFloat { 1e-6 }

    func frames() -> [(leaf: Leaf, frame: CGRect)] {
        var result: [(leaf: Leaf, frame: CGRect)] = []
        func visit(_ node: PaneNode<Leaf>, in frame: CGRect) {
            switch node.content {
            case .leaf(let leaf):
                result.append((leaf, frame))
            case .split(.horizontal, let first, let second):
                let width = frame.width * node.ratio
                visit(first, in: CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height))
                visit(second, in: CGRect(x: frame.minX + width, y: frame.minY, width: frame.width - width, height: frame.height))
            case .split(.vertical, let first, let second):
                let height = frame.height * node.ratio
                visit(first, in: CGRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height))
                visit(second, in: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: frame.height - height))
            }
        }
        visit(root, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return result
    }

    func neighbor(of leaf: Leaf, direction: PaneNavigation) -> Leaf? {
        let all = leaves
        guard all.count > 1, let index = all.firstIndex(where: { $0 === leaf }) else { return nil }
        switch direction {
        case .previous: return all[(index + all.count - 1) % all.count]
        case .next: return all[(index + 1) % all.count]
        case .up, .down, .left, .right: return spatialNeighbor(of: leaf, direction: direction)
        }
    }

    /// Picks the closest pane in the given direction that overlaps the current
    /// one on the other axis, and of those the one overlapping it most.
    private func spatialNeighbor(of leaf: Leaf, direction: PaneNavigation) -> Leaf? {
        let frames = frames()
        guard let origin = frames.first(where: { $0.leaf === leaf })?.frame else { return nil }
        var best: (leaf: Leaf, distance: CGFloat, overlap: CGFloat)?
        for (other, candidate) in frames where other !== leaf {
            let distance: CGFloat
            let overlap: CGFloat
            switch direction {
            case .right:
                distance = candidate.minX - origin.maxX
                overlap = min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY)
            case .left:
                distance = origin.minX - candidate.maxX
                overlap = min(origin.maxY, candidate.maxY) - max(origin.minY, candidate.minY)
            case .up:
                distance = candidate.minY - origin.maxY
                overlap = min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX)
            case .down:
                distance = origin.minY - candidate.maxY
                overlap = min(origin.maxX, candidate.maxX) - max(origin.minX, candidate.minX)
            case .previous, .next:
                return nil
            }
            guard distance >= -Self.tolerance, overlap > Self.tolerance else { continue }
            if let current = best, (distance, -overlap) >= (current.distance, -current.overlap) { continue }
            best = (other, distance, overlap)
        }
        return best?.leaf
    }
}
