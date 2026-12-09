import Foundation

/// A node of the folder tree rebuilt from the flat list of archive entries.
final class ArchiveTreeNode {
    let name: String
    var entry: ArchiveEntry?
    var children: [ArchiveTreeNode] = []
    let isDirectory: Bool

    private var index: [String: ArchiveTreeNode] = [:]

    init(name: String, isDirectory: Bool, entry: ArchiveEntry? = nil) {
        self.name = name
        self.isDirectory = isDirectory
        self.entry = entry
    }

    var fileCount: Int {
        if !isDirectory { return 1 }
        return children.reduce(0) { $0 + $1.fileCount }
    }

    var totalSize: Int64 {
        if !isDirectory { return entry?.size ?? 0 }
        return children.reduce(0) { $0 + $1.totalSize }
    }

    func child(named name: String, isDirectory: Bool) -> ArchiveTreeNode {
        if let existing = index[name] { return existing }
        let node = ArchiveTreeNode(name: name, isDirectory: isDirectory)
        index[name] = node
        children.append(node)
        return node
    }

    /// Bytes used to order this node: the aggregate size of a folder, the size of a file.
    var sortSize: Int64 { isDirectory ? totalSize : (entry?.size ?? 0) }

    /// Orders the children of every folder. Folders always come first, then the chosen column;
    /// equal values fall back to the name so the order stays predictable.
    func sortRecursively(by sort: ArchiveSort = .default) {
        // Sizes and dates are read once per node: a folder's aggregate size walks its subtree.
        let keyed = children.map { (node: $0, size: $0.sortSize, date: $0.entry?.modified) }
        children = keyed.sorted { lhs, rhs in
            if lhs.node.isDirectory != rhs.node.isDirectory { return lhs.node.isDirectory }

            switch sort.column {
            case .name:
                let result = lhs.node.name.localizedCaseInsensitiveCompare(rhs.node.name)
                if result != .orderedSame {
                    return sort.ascending ? result == .orderedAscending : result == .orderedDescending
                }
            case .size:
                if lhs.size != rhs.size { return sort.ascending ? lhs.size < rhs.size : lhs.size > rhs.size }
            case .date:
                // Entries without a date always go last, whatever the direction.
                switch (lhs.date, rhs.date) {
                case (nil, nil):
                    break
                case (nil, _):
                    return false
                case (_, nil):
                    return true
                case let (left?, right?):
                    if left != right { return sort.ascending ? left < right : left > right }
                }
            }

            return lhs.node.name.localizedCaseInsensitiveCompare(rhs.node.name) == .orderedAscending
        }
        .map(\.node)

        children.forEach { $0.sortRecursively(by: sort) }
    }
}

/// Column the rows of every folder are ordered by.
enum ArchiveSortColumn: String, CaseIterable {
    case name
    case size
    case date
}

/// How the rows of every folder are ordered.
struct ArchiveSort: Equatable {
    var column: ArchiveSortColumn = .name
    var ascending: Bool = true

    /// The order the preview has always used: folders first, then names from A to Z.
    static let `default` = ArchiveSort()
}

enum ArchiveTree {
    /// Rebuilds a hierarchy from flat paths. Archives that omit directory entries (tar, 7z)
    /// still produce a proper tree.
    static func build(entries: [ArchiveEntry], sort: ArchiveSort = .default) -> [ArchiveTreeNode] {
        let root = ArchiveTreeNode(name: "", isDirectory: true)

        for entry in entries where !entry.isAppleMetadata {
            let components = entry.path.split(separator: "/").map(String.init)
            guard !components.isEmpty else { continue }

            var node = root
            for (offset, component) in components.enumerated() {
                let isLast = offset == components.count - 1
                let isDirectory = isLast ? entry.isDirectory : true
                node = node.child(named: component, isDirectory: isDirectory)
                if isLast {
                    if node.entry == nil { node.entry = entry }
                }
            }
        }

        root.sortRecursively(by: sort)
        return root.children
    }

    /// Depth-first flattening for rendering: (node, depth).
    static func flatten(_ nodes: [ArchiveTreeNode], depth: Int = 0) -> [(node: ArchiveTreeNode, depth: Int)] {
        var result: [(ArchiveTreeNode, Int)] = []
        for node in nodes {
            result.append((node, depth))
            if node.isDirectory {
                result.append(contentsOf: flatten(node.children, depth: depth + 1))
            }
        }
        return result
    }
}
