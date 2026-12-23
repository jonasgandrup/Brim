import ApplicationServices

/// Several attributes of one element in a single round trip to its app, since each read on its own is another.
/// Some apps only answer individual reads, so those are made one at a time, and only for what's asked.
struct AXAttributes {
    private let element: AXUIElement
    private let keys: [String]
    private let batch: [AnyObject]?

    /// Nil when the app isn't answering or the element is gone: asking again would only wait again.
    init?(_ element: AXUIElement, _ keys: [String]) {
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &values)
        if status == .cannotComplete || status == .invalidUIElement { return nil }
        let answers = values as? [AnyObject]
        self.element = element
        self.keys = keys
        batch = status == .success && answers?.count == keys.count ? answers : nil
    }

    subscript(key: String) -> CFTypeRef? {
        guard let batch else { return Self.read(element, key) }
        return keys.firstIndex(of: key).map { batch[$0] }
    }
    func point(_ key: String) -> CGPoint? {
        var point = CGPoint.zero
        return value(key).map { AXValueGetValue($0, .cgPoint, &point) } == true ? point : nil
    }
    func size(_ key: String) -> CGSize? {
        var size = CGSize.zero
        return value(key).map { AXValueGetValue($0, .cgSize, &size) } == true ? size : nil
    }
    /// A missing attribute comes back in a batch as an error of this same type, which then holds no point or size.
    private func value(_ key: String) -> AXValue? {
        guard let value = self[key], CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXValue.self)
    }

    static func read(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }
    /// An attribute that is itself an element, such as a window's close button.
    static func element(_ element: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = read(element, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }
}
