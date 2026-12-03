// Copyright 2026 QuickDesk Authors

import AppKit
import ApplicationServices

private let toolName = "get_accessibility_tree"

private struct ToolFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func boundedText(_ raw: Any?) -> String? {
    guard let raw = raw as? String, !raw.isEmpty else { return nil }
    return String(raw.unicodeScalars.prefix(160))
}

private func windowAttribute(_ element: AXUIElement, _ name: String) -> AXUIElement? {
    guard let value = attribute(element, name), CFGetTypeID(value) == AXUIElementGetTypeID() else {
        return nil
    }
    return (value as! AXUIElement)
}

private struct Snapshot {
    let maxNodes: Int
    let maxDepth: Int
    // Leave headroom for the enclosing JSON messages on the Skill Bridge.
    private var remainingBytes = 20 * 1024
    private let deadline = ProcessInfo.processInfo.systemUptime + 3
    private(set) var nodes: [[String: Any]] = []
    private(set) var truncated = false

    init(maxNodes: Int, maxDepth: Int) {
        self.maxNodes = maxNodes
        self.maxDepth = maxDepth
    }

    private var hasRoom: Bool {
        nodes.count < maxNodes && remainingBytes > 0 &&
            ProcessInfo.processInfo.systemUptime < deadline
    }

    mutating func visit(_ element: AXUIElement, parent: Int?, depth: Int) {
        guard hasRoom else {
            truncated = true
            return
        }

        let attributes = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute,
            kAXDescriptionAttribute, kAXEnabledAttribute, kAXFocusedAttribute,
        ]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(
            element, attributes as CFArray, [], &values
        ) == .success, let values = values as? [Any], values.count == attributes.count,
              let role = boundedText(values[0]) else {
            truncated = true
            return
        }
        let subrole = boundedText(values[1])
        let secure = role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole
        let id = nodes.count + 1
        var row: [String: Any] = ["id": id, "role": role]
        row["parent"] = parent
        row["subrole"] = subrole
        if secure {
            row["redacted"] = true
        } else {
            row["title"] = boundedText(values[2])
            row["description"] = boundedText(values[3])
            row["enabled"] = values[4] as? Bool
            row["focused"] = values[5] as? Bool
            if role == kAXStaticTextRole {
                row["text"] = boundedText(attribute(element, kAXValueAttribute))
            }
        }

        guard let encoded = try? JSONSerialization.data(withJSONObject: row),
              encoded.count + 1 <= remainingBytes else {
            truncated = true
            return
        }
        nodes.append(row)
        remainingBytes -= encoded.count + 1
        if secure { return }

        var childCount: CFIndex = 0
        guard AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &childCount) == .success,
              childCount > 0 else { return }
        guard depth < maxDepth, hasRoom else {
            truncated = true
            return
        }
        let limit = min(childCount, maxNodes - nodes.count)
        if limit < childCount { truncated = true }
        var children: CFArray?
        guard AXUIElementCopyAttributeValues(
            element, kAXChildrenAttribute as CFString, 0, limit, &children
        ) == .success, let children = children as? [AXUIElement] else {
            truncated = true
            return
        }
        for child in children {
            guard hasRoom else {
                truncated = true
                break
            }
            visit(child, parent: id, depth: depth + 1)
        }
    }
}

private func readTree(_ args: [String: Any]) throws -> [String: Any] {
    func limit(_ name: String, _ defaultValue: Int, _ maximum: Int) throws -> Int {
        guard let raw = args[name] else { return defaultValue }
        guard let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              let integer = Int(value.stringValue), (1...maximum).contains(integer) else {
            throw ToolFailure(message: "\(name) must be an integer from 1 to \(maximum).")
        }
        return integer
    }

    let depth = try limit("max_depth", 6, 10)
    let nodes = try limit("max_nodes", 100, 200)
    guard AXIsProcessTrusted() else {
        throw ToolFailure(message: "Allow QuickDesk Accessibility access in macOS System Settings on the remote Mac, or use screenshot.")
    }

    let workspace = NSWorkspace.shared
    let target: NSRunningApplication
    if let rawSelector = args["app"] {
        guard let selector = rawSelector as? String, !selector.isEmpty, selector.utf8.count <= 256 else {
            throw ToolFailure(message: "app must be a running application name or bundle ID.")
        }
        let matches = workspace.runningApplications.filter {
            $0.bundleIdentifier?.caseInsensitiveCompare(selector) == .orderedSame ||
                $0.localizedName?.caseInsensitiveCompare(selector) == .orderedSame
        }
        guard matches.count == 1 else {
            throw ToolFailure(message: matches.isEmpty ? "Application is not running." : "More than one application matched; specify a unique bundle ID.")
        }
        target = matches[0]
    } else {
        guard let frontmost = workspace.frontmostApplication else {
            throw ToolFailure(message: "The remote Mac has no frontmost application.")
        }
        target = frontmost
    }

    let system = AXUIElementCreateSystemWide()
    AXUIElementSetMessagingTimeout(system, 0.2)
    let application = AXUIElementCreateApplication(target.processIdentifier)
    guard let window = windowAttribute(application, kAXFocusedWindowAttribute)
            ?? windowAttribute(application, kAXMainWindowAttribute) else {
        throw ToolFailure(message: "The application has no accessible window. Use screenshot to inspect the desktop.")
    }

    var snapshot = Snapshot(maxNodes: nodes, maxDepth: depth)
    snapshot.visit(window, parent: nil, depth: 0)
    guard !snapshot.nodes.isEmpty else {
        throw ToolFailure(message: "The window's accessibility tree could not be read. Use screenshot to inspect the desktop.")
    }

    return [
        "app": target.localizedName ?? "",
        "bundle_id": target.bundleIdentifier ?? "",
        "nodes": snapshot.nodes,
        "truncated": snapshot.truncated,
    ]
}

// The built-in skill host launches this macOS helper as a local MCP server.
private let schema: [String: Any] = [
    "name": toolName,
    "description": "Read the native accessibility tree of the focused window on a remote Mac.",
    "inputSchema": [
        "type": "object",
        "properties": [
            "app": ["type": "string", "description": "Exact running application name or bundle ID. Defaults to the frontmost app."],
            "max_depth": ["type": "integer", "minimum": 1, "maximum": 10, "default": 6],
            "max_nodes": ["type": "integer", "minimum": 1, "maximum": 200, "default": 100],
        ],
        "additionalProperties": false,
    ],
]

private func response(to request: [String: Any]) throws -> [String: Any]? {
    guard let id = request["id"] else { return nil }
    var reply: [String: Any] = ["jsonrpc": "2.0", "id": id]
    switch request["method"] as? String {
    case "initialize":
        reply["result"] = [
            "protocolVersion": "2024-11-05",
            "capabilities": ["tools": [String: Any]()],
            "serverInfo": ["name": "ax-tree", "version": "0.1.0"],
        ] as [String: Any]
    case "ping":
        reply["result"] = [String: Any]()
    case "tools/list":
        reply["result"] = ["tools": [schema]]
    case "tools/call":
        guard let params = request["params"] as? [String: Any],
              params["name"] as? String == toolName else {
            reply["error"] = ["code": -32602, "message": "Unknown tool."]
            return reply
        }
        do {
            let tree = try readTree(params["arguments"] as? [String: Any] ?? [:])
            let data = try JSONSerialization.data(withJSONObject: tree, options: .sortedKeys)
            reply["result"] = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
        } catch {
            reply["error"] = ["code": -32000, "message": error.localizedDescription]
        }
    default:
        reply["error"] = ["code": -32601, "message": "Method not found."]
    }
    return reply
}

while let line = readLine() {
    do {
        guard let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let reply = try response(to: request) else { continue }
        let data = try JSONSerialization.data(withJSONObject: reply)
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    } catch {
        FileHandle.standardError.write(Data("Invalid MCP message.\n".utf8))
    }
}
