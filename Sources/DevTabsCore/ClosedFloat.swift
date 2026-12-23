import Foundation

/// Una flotante que se cerró hace poco: si su app se vuelve a abrir enseguida (se reinició o se colgó), vuelve a este lugar.
public struct ClosedFloat: Equatable, Sendable {
    /// Cuánto se la espera. Es corto para que no se acumulen lugares de ventanas que ya no van a volver.
    public static let lifetime: TimeInterval = 300

    public var identity: WindowIdentity
    public var process: Int32
    public var place: FreePlace
    public var closedAt: Date

    public init(identity: WindowIdentity, process: Int32, place: FreePlace, closedAt: Date) {
        self.identity = identity
        self.process = process
        self.place = place
        self.closedAt = closedAt
    }

    public func isExpired(at now: Date) -> Bool { now.timeIntervalSince(closedAt) > Self.lifetime }

    /// Sólo vuelve con el mismo título y en otro proceso: una ventana que se cierra y se abre sin salir de la app entra como nueva.
    public func matches(_ identity: WindowIdentity, process: Int32, at now: Date) -> Bool {
        !isExpired(at: now) && !identity.title.isEmpty && identity == self.identity && process != self.process
    }
}

/// Le hace lugar a una ventana que vuelve: mientras no estuvo, las que tapaba quedaron numeradas como si no existiera.
public func openOrder(_ order: Int, in workspace: String, places: [WindowID: FreePlace]) -> [WindowID: FreePlace] {
    places.mapValues { place in
        guard place.workspace == workspace, place.order >= order else { return place }
        var place = place
        place.order += 1
        return place
    }
}
