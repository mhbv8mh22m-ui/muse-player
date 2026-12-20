import Foundation

/// Minimal HTML parser + CSS-ish selector engine backing the TVBox host
/// helpers pdfa / pdfh / pd (the "jsoup" functions drpy rules rely on).
/// Supports: tag, .class, #id, [attr], [attr=v], [attr*=v], [attr^=v],
/// [attr$=v], descendant and child (>) combinators, comma groups, and
/// :eq(n) / :first / :last / :gt(n) / :lt(n) position filters.
/// This is deliberately small; it is not a browser DOM.
enum HTMLSelector {

    final class Node {
        var tag: String
        var attributes: [String: String] = [:]
        var children: [Node] = []
        var textParts: [String] = []
        weak var parent: Node?

        init(tag: String) { self.tag = tag }

        var text: String {
            var out = textParts.joined()
            for child in children { out += child.text }
            return out
                .replacingOccurrences(of: "\\s+", with: " ",
                                      options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }

        var innerHTML: String {
            children.map(\.outerHTML).joined()
        }

        var outerHTML: String {
            if tag == "#root" { return innerHTML }
            let attrs = attributes
                .map { " \($0.key)=\"\($0.value)\"" }.joined()
            let body = textParts.joined() + innerHTML
            return "<\(tag)\(attrs)>\(body)</\(tag)>"
        }

        func descendants() -> [Node] {
            var out: [Node] = []
            for child in children {
                out.append(child)
                out.append(contentsOf: child.descendants())
            }
            return out
        }
    }

    private static let voidTags: Set<String> = [
        "br", "img", "hr", "input", "meta", "link", "source", "area",
        "base", "col", "embed", "track", "wbr"
    ]

    static func parse(_ html: String) -> Node {
        let root = Node(tag: "#root")
        var stack: [Node] = [root]
        var index = html.startIndex

        while index < html.endIndex {
            if html[index] == "<" {
                guard let close = html[index...].firstIndex(of: ">") else { break }
                let rawTag = String(html[html.index(after: index)..<close])
                index = html.index(after: close)
                handleTag(rawTag, stack: &stack)
            } else {
                let next = html[index...].firstIndex(of: "<") ?? html.endIndex
                let text = String(html[index..<next])
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    stack.last?.textParts.append(decodeEntities(text))
                }
                index = next
            }
        }
        return root
    }

    private static func handleTag(_ raw: String, stack: inout [Node]) {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("!") else { return }

        if trimmed.hasPrefix("/") {
            let name = trimmed.dropFirst()
                .split(separator: " ").first.map(String.init)?.lowercased() ?? ""
            while stack.count > 1 {
                let popped = stack.removeLast()
                if popped.tag == name { break }
            }
            return
        }

        let selfClosing = trimmed.hasSuffix("/")
        let body = selfClosing ? String(trimmed.dropLast()) : trimmed
        let parts = body.split(separator: " ", maxSplits: 1)
        guard let first = parts.first else { return }
        let tag = first.lowercased()
        let node = Node(tag: tag)
        if parts.count > 1 {
            node.attributes = parseAttributes(String(parts[1]))
        }
        node.parent = stack.last
        stack.last?.children.append(node)
        if !selfClosing && !voidTags.contains(tag) {
            stack.append(node)
        }
    }

    private static func parseAttributes(_ text: String) -> [String: String] {
        var attrs: [String: String] = [:]
        let pattern = #"([a-zA-Z0-9_:\-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return attrs }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            func group(_ i: Int) -> String? {
                guard match.range(at: i).location != NSNotFound,
                      let r = Range(match.range(at: i), in: text) else { return nil }
                return String(text[r])
            }
            if let name = group(1) {
                attrs[name.lowercased()] = decodeEntities(group(2) ?? group(3) ?? group(4) ?? "")
            }
        }
        return attrs
    }

    static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&nbsp;", with: " ")
    }

    // MARK: Selector matching

    struct Compound {
        var tag: String?
        var id: String?
        var classes: [String] = []
        var attrChecks: [(name: String, op: String, value: String)] = []
        var position: (kind: String, index: Int)?
    }

    static func select(_ root: Node, selector: String) -> [Node] {
        var results: [Node] = []
        for group in splitTopLevel(selector, by: ",") {
            results.append(contentsOf: selectGroup(root, group: group))
        }
        // De-duplicate, keep document order as discovered.
        var seen = Set<ObjectIdentifier>()
        return results.filter { seen.insert(ObjectIdentifier($0)).inserted }
    }

    private static func selectGroup(_ root: Node, group: String) -> [Node] {
        // Tokenize into compounds separated by " " (descendant) or ">" (child).
        var steps: [(combinator: String, compound: Compound)] = []
        var current = ""
        var combinator = " "
        var bracketDepth = 0

        func flush() {
            let text = current.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty {
                steps.append((combinator, parseCompound(text)))
            }
            current = ""
        }

        for char in group {
            if char == "[" { bracketDepth += 1 }
            if char == "]" { bracketDepth -= 1 }
            if bracketDepth == 0 && char == ">" {
                flush()
                combinator = ">"
            } else if bracketDepth == 0 && char == " " {
                if !current.trimmingCharacters(in: .whitespaces).isEmpty {
                    flush()
                    combinator = " "
                }
            } else {
                current.append(char)
            }
        }
        flush()

        var currentNodes = [root]
        for step in steps {
            var next: [Node] = []
            for node in currentNodes {
                let pool = step.combinator == ">"
                    ? node.children
                    : node.descendants()
                next.append(contentsOf: pool.filter { matches($0, step.compound) })
            }
            if let position = step.compound.position {
                next = applyPosition(next, position)
            }
            currentNodes = next
        }
        return currentNodes
    }

    private static func applyPosition(
        _ nodes: [Node], _ position: (kind: String, index: Int)
    ) -> [Node] {
        switch position.kind {
        case "eq":
            let i = position.index < 0 ? nodes.count + position.index : position.index
            return nodes.indices.contains(i) ? [nodes[i]] : []
        case "first": return Array(nodes.prefix(1))
        case "last": return Array(nodes.suffix(1))
        case "gt": return Array(nodes.dropFirst(position.index + 1))
        case "lt": return Array(nodes.prefix(max(0, position.index)))
        default: return nodes
        }
    }

    private static func parseCompound(_ text: String) -> Compound {
        var compound = Compound()
        var rest = Substring(text)

        // Position pseudo-class at the end, e.g. :eq(2)
        if let colon = rest.lastIndex(of: ":") {
            let pseudo = String(rest[rest.index(after: colon)...])
            if pseudo.hasPrefix("eq(") || pseudo.hasPrefix("gt(")
                || pseudo.hasPrefix("lt(") {
                let number = pseudo.dropFirst(3).dropLast()
                compound.position = (String(pseudo.prefix(2)), Int(number) ?? 0)
                rest = rest[..<colon]
            } else if pseudo == "first" || pseudo == "last" {
                compound.position = (pseudo, 0)
                rest = rest[..<colon]
            }
        }

        // Attribute checks [name], [name=v], [name*=v] ...
        while let open = rest.firstIndex(of: "["),
              let close = rest[open...].firstIndex(of: "]") {
            let inner = String(rest[rest.index(after: open)..<close])
            if let check = parseAttrCheck(inner) {
                compound.attrChecks.append(check)
            }
            rest.removeSubrange(open...close)
        }

        // Tag / #id / .class pieces
        var token = ""
        var mode: Character = "t"
        func flushToken() {
            guard !token.isEmpty else { return }
            switch mode {
            case "#": compound.id = token
            case ".": compound.classes.append(token)
            default: compound.tag = token.lowercased()
            }
            token = ""
        }
        for char in rest {
            if char == "#" || char == "." {
                flushToken()
                mode = char
            } else {
                token.append(char)
            }
        }
        flushToken()
        if compound.tag == "*" { compound.tag = nil }
        return compound
    }

    private static func parseAttrCheck(
        _ inner: String
    ) -> (name: String, op: String, value: String)? {
        for op in ["*=", "^=", "$=", "~=", "="] where inner.contains(op) {
            let parts = inner.components(separatedBy: op)
            guard parts.count >= 2 else { continue }
            let name = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = parts.dropFirst().joined(separator: op)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            return (name, op, value)
        }
        let name = inner.trimmingCharacters(in: .whitespaces).lowercased()
        return name.isEmpty ? nil : (name, "", "")
    }

    private static func matches(_ node: Node, _ compound: Compound) -> Bool {
        if let tag = compound.tag, node.tag != tag { return false }
        if let id = compound.id, node.attributes["id"] != id { return false }
        let classList = (node.attributes["class"] ?? "")
            .split(separator: " ").map(String.init)
        for required in compound.classes where !classList.contains(required) {
            return false
        }
        for check in compound.attrChecks {
            guard let actual = node.attributes[check.name] else { return false }
            switch check.op {
            case "=": if actual != check.value { return false }
            case "*=": if !actual.contains(check.value) { return false }
            case "^=": if !actual.hasPrefix(check.value) { return false }
            case "$=": if !actual.hasSuffix(check.value) { return false }
            case "~=":
                if !actual.split(separator: " ").map(String.init)
                    .contains(check.value) { return false }
            default: break
            }
        }
        return true
    }

    private static func splitTopLevel(_ text: String, by separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var depth = 0
        for char in text {
            if char == "[" { depth += 1 }
            if char == "]" { depth -= 1 }
            if char == separator && depth == 0 {
                parts.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    // MARK: TVBox host helpers (pdfa / pdfh / pd)

    /// pdfa(html, selector) -> [outerHTML]
    static func pdfa(html: String, selector: String) -> [String] {
        select(parse(html), selector: selector).map(\.outerHTML)
    }

    /// pdfh(html, "selector&&attr") -> text / attribute / inner HTML.
    /// With no "&&", returns the element's text. "&&Text" and "&&Html"
    /// are the drpy spellings.
    static func pdfh(html: String, rule: String) -> String {
        let parts = rule.components(separatedBy: "&&")
        let selector = parts.first?.trimmingCharacters(in: .whitespaces) ?? ""
        let attr = parts.count > 1
            ? parts.last!.trimmingCharacters(in: .whitespaces) : "Text"
        let root = parse(html)
        let node = selector.isEmpty ? root : select(root, selector: selector).first
        guard let node else { return "" }
        switch attr.lowercased() {
        case "text": return node.text
        case "html": return node.innerHTML
        default: return node.attributes[attr.lowercased()] ?? ""
        }
    }

    /// pd(html, rule, baseURL) -> pdfh with the result resolved as a URL.
    static func pd(html: String, rule: String, baseURL: String) -> String {
        let value = pdfh(html: html, rule: rule)
        guard !value.isEmpty, !value.hasPrefix("http") else { return value }
        if value.hasPrefix("//") { return "https:" + value }
        if let base = URL(string: baseURL),
           let resolved = URL(string: value, relativeTo: base) {
            return resolved.absoluteString
        }
        return value
    }
}
