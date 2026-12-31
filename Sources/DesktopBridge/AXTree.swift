import AppKit
import ApplicationServices

enum AXTree {
    // Batch structural attributes without reading values, names, labels or descriptions.
    private static let attributes =
        [
            kAXRoleAttribute, kAXSubroleAttribute, "AXFrame",
            kAXIdentifierAttribute, "AXDOMIdentifier", "AXDOMClassList",
            "AXHidden",
        ] as CFArray

    static func node(_ element: AXUIElement) throws -> TreeNode {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &raw) == .success,
            let values = raw as? [AnyObject], values.count == CFArrayGetCount(attributes),
            let role = values[0] as? String
        else { throw BridgeError.ambiguous }
        let frame = AXUIElement.rect(values[2])
        let markers =
            [values[1], values[3], values[4]].compactMap { $0 as? String }
            + (values[5] as? [String] ?? [])
        let url = role == "AXWebArea" ? element.attribute(kAXURLAttribute) : nil
        let document = (url as? URL)?.absoluteString ?? (url as? String)
        let hidden = values[6] as? Bool == true
        return TreeNode(
            role: hidden ? "AXHidden" : role, markers: hidden ? [] : markers, frame: frame,
            document: hidden ? nil : document, live: element,
            children: {
                if hidden { return [] }
                var count: CFIndex = 0
                let status = AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count)
                if status == .attributeUnsupported || status == .noValue { return [] }
                guard status == .success && count <= 1500 else { throw BridgeError.ambiguous }
                if count == 0 { return [] }
                guard let children = element.attribute(kAXChildrenAttribute) as? [AXUIElement],
                    children.count == count
                else { throw BridgeError.ambiguous }
                return try children.map { try node($0) }
            },
            value: { element.attribute(kAXValueAttribute) as? String },
            writable: {
                var writable = DarwinBoolean(false)
                return (element.attribute(kAXEnabledAttribute) as? Bool == true)
                    && AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable) == .success
                    && writable.boolValue
            },
            characterCount: { element.attribute(kAXNumberOfCharactersAttribute) as? Int })
    }
}
