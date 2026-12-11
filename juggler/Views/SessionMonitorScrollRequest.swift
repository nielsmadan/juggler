import Foundation

enum SessionMonitorScrollRequest: Equatable {
    case keepTop(SessionMonitorViewport.Head)
    case selection(sessionID: String)
    case focus(sessionID: String, revealID: UUID)

    func coalesced(replacingPending pending: Self?) -> Self {
        guard let pending else { return self }
        switch (self, pending) {
        case (.keepTop, .selection), (.keepTop, .focus):
            return pending
        case let (.selection(id), .focus(pendingID, _)) where id == pendingID:
            return pending
        default:
            return self
        }
    }
}

struct SessionMonitorViewport {
    struct Head: Equatable {
        let headerID: String
        let rowID: String
        let followsLeadingHeader: Bool

        var targetID: String { followsLeadingHeader ? headerID : rowID }
    }

    var head: Head?
    var isAtTop = true

    func correction(for newHead: Head?, isScrolling: Bool) -> SessionMonitorScrollRequest? {
        guard isAtTop, !isScrolling, let head, let newHead, newHead != head else { return nil }
        return .keepTop(newHead)
    }
}
