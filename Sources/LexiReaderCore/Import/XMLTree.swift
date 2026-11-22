import Foundation

/// A tiny DOM built with `XMLParser`. Element names are stored without namespace
/// prefixes ("dc:title" → "title"), which is all OPF, NCX and FB2 need.
public enum XMLTree {
    public final class Node {
        public let name: String
        public let attributes: [String: String]
        public var children: [Node] = []
        /// Text and child elements in document order (for mixed content like <p>a <em>b</em> c</p>).
        fileprivate var segments: [Segment] = []

        enum Segment {
            case text(String)
            case node(Node)
        }

        init(name: String, attributes: [String: String]) {
            self.name = name
            self.attributes = attributes
        }

        /// All text inside the element, whitespace-normalized.
        public var text: String {
            HTMLText.normalizeWhitespace(rawText)
        }

        var rawText: String {
            segments.map { segment -> String in
                switch segment {
                case .text(let text): text
                case .node(let node): node.rawText
                }
            }.joined()
        }

        /// First descendant (depth-first) with this local name.
        public func first(_ name: String) -> Node? {
            for child in children {
                if child.name == name { return child }
                if let found = child.first(name) { return found }
            }
            return nil
        }

        /// All descendants with this local name, in document order.
        public func all(_ name: String) -> [Node] {
            var result: [Node] = []
            for child in children {
                if child.name == name { result.append(child) }
                result += child.all(name)
            }
            return result
        }
    }

    public static func parse(_ data: Data) throws -> Node {
        let delegate = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        if !parser.parse(), delegate.root.children.isEmpty {
            throw BookImportError.unreadable(parser.parserError?.localizedDescription ?? "XML error")
        }
        return delegate.root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        let root = Node(name: "#document", attributes: [:])
        private var stack: [Node] = []

        override init() {
            super.init()
            stack = [root]
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let local = elementName.split(separator: ":").last.map(String.init) ?? elementName
            var attributes: [String: String] = [:]
            for (key, value) in attributeDict {
                attributes[key.split(separator: ":").last.map(String.init) ?? key] = value
            }
            let node = Node(name: local, attributes: attributes)
            stack.last?.children.append(node)
            stack.last?.segments.append(.node(node))
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            if stack.count > 1 { stack.removeLast() }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.segments.append(.text(string))
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            stack.last?.segments.append(.text(String(decoding: CDATABlock, as: UTF8.self)))
        }
    }
}
