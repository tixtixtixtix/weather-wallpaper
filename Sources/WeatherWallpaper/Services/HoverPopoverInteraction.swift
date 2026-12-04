import Foundation

enum HoverOpenDelay {
    static let defaultDelay: Double = 0.0
    static let minimum: Double = 0.0
    static let maximum: Double = 0.5
    static let step: Double = 0.05
    static let instantThreshold: Double = 0.001

    static func clamped(_ value: Double) -> Double {
        guard value.isFinite else { return defaultDelay }
        return min(maximum, max(minimum, value))
    }

    static func isInstant(_ value: Double) -> Bool {
        clamped(value) <= instantThreshold
    }

    static func formatted(_ value: Double) -> String {
        let resolved = clamped(value)
        if resolved <= instantThreshold {
            return "Instant"
        }
        return String(format: "%.2fs", resolved)
    }
}

/// Pure value-type state machine coordinating hover-open, hover-delay, click toggle,
/// and sheet-safe hover-close behavior for the menu-bar weather popover.
struct HoverPopoverInteraction: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case open
        case close
        case scheduleOpen
        case cancelOpen
        case scheduleClose
        case cancelClose
    }

    private(set) var isEnabled: Bool
    private(set) var openDelay: Double
    private(set) var isOpen = false
    private(set) var isOpenScheduled = false
    private(set) var isPointerOverStatusItem = false
    private(set) var isPointerOverPopover = false
    private(set) var isSheetPresented = false

    init(isEnabled: Bool = false, openDelay: Double = HoverOpenDelay.defaultDelay) {
        self.isEnabled = isEnabled
        self.openDelay = HoverOpenDelay.clamped(openDelay)
    }

    mutating func statusItemEntered() -> [Action] {
        isPointerOverStatusItem = true
        guard isEnabled else { return [] }
        if isOpen {
            return [.cancelClose]
        }
        if HoverOpenDelay.isInstant(openDelay) {
            isOpenScheduled = false
            isOpen = true
            return [.cancelClose, .open]
        }
        isOpenScheduled = true
        return [.cancelClose, .scheduleOpen]
    }

    mutating func statusItemExited() -> [Action] {
        isPointerOverStatusItem = false
        var actions: [Action] = []
        if isOpenScheduled {
            isOpenScheduled = false
            actions.append(.cancelOpen)
        }
        if isEnabled && isOpen && !isPointerOverPopover && !isSheetPresented {
            actions.append(.scheduleClose)
        }
        return actions
    }

    mutating func popoverEntered() -> [Action] {
        isPointerOverPopover = true
        return [.cancelClose]
    }

    mutating func popoverExited() -> [Action] {
        isPointerOverPopover = false
        if isEnabled && isOpen && !isPointerOverStatusItem && !isSheetPresented {
            return [.scheduleClose]
        }
        return []
    }

    mutating func openTimerFired() -> [Action] {
        guard isEnabled, isOpenScheduled, isPointerOverStatusItem, !isOpen else {
            isOpenScheduled = false
            return []
        }
        isOpenScheduled = false
        isOpen = true
        return [.open]
    }

    mutating func closeTimerFired() -> [Action] {
        guard isEnabled, isOpen, !isPointerOverStatusItem, !isPointerOverPopover, !isSheetPresented else {
            return []
        }
        isOpen = false
        return [.close]
    }

    mutating func statusItemClicked() -> [Action] {
        var actions: [Action] = []
        if isOpenScheduled {
            isOpenScheduled = false
            actions.append(.cancelOpen)
        }
        if isOpen {
            isOpen = false
            actions.append(.cancelClose)
            actions.append(.close)
        } else {
            isOpen = true
            actions.append(.cancelClose)
            actions.append(.open)
        }
        return actions
    }

    mutating func setEnabled(_ enabled: Bool) -> [Action] {
        isEnabled = enabled
        guard !enabled else { return [] }
        var actions: [Action] = [.cancelClose]
        if isOpenScheduled {
            isOpenScheduled = false
            actions.append(.cancelOpen)
        }
        return actions
    }

    mutating func setOpenDelay(_ delay: Double) -> [Action] {
        openDelay = HoverOpenDelay.clamped(delay)
        if isOpenScheduled && HoverOpenDelay.isInstant(openDelay) {
            isOpenScheduled = false
            isOpen = true
            return [.cancelOpen, .open]
        }
        return []
    }

    mutating func setSheetPresented(_ presented: Bool) -> [Action] {
        isSheetPresented = presented
        if presented {
            return [.cancelClose]
        }
        if isEnabled && isOpen && !isPointerOverStatusItem && !isPointerOverPopover {
            return [.scheduleClose]
        }
        return []
    }

    mutating func popoverDidCloseExternally() -> [Action] {
        isOpen = false
        isPointerOverPopover = false
        isSheetPresented = false
        var actions: [Action] = [.cancelClose]
        if isOpenScheduled {
            isOpenScheduled = false
            actions.append(.cancelOpen)
        }
        return actions
    }
}
