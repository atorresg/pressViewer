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

    func sortRecursively() {
        children.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        children.forEach { $0.sortRecursively() }
    }
}

enum ArchiveTree {
    /// Rebuilds a hierarchy from flat paths. Archives that omit directory entries (tar, 7z)
    /// still produce a proper tree.
    static func build(entries: [ArchiveEntry]) -> [ArchiveTreeNode] {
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

        root.sortRecursively()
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
