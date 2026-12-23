import CoreGraphics

/// Dónde estaba una ventana que devTabs no acomoda (flotante o en un workspace con el tiling apagado). `frame` se mide desde la
/// esquina de su monitor, para que valga aunque los monitores cambien de lugar entre sí. `order` es 0 para la de más adelante.
public struct FreePlace: Codable, Equatable, Sendable {
    public var workspace: String
    public var frame: CGRect
    public var order: Int

    public init(workspace: String, frame: CGRect, on display: CGRect, order: Int = 0) {
        self.workspace = workspace
        self.frame = frame.offsetBy(dx: -display.minX, dy: -display.minY)
        self.order = order
    }

    /// El lugar en la pantalla de ahora. Si el monitor cambió y ahí la ventana casi no se vería, se corre lo justo para que entre.
    public func rect(on display: CGRect) -> CGRect {
        var rect = frame.offsetBy(dx: display.minX, dy: display.minY)
        let shown = rect.intersection(display)
        guard shown.isNull || shown.width < min(100, rect.width) || shown.height < min(100, rect.height) || rect.minY < display.minY else { return rect }
        rect.origin.x = max(display.minX, min(rect.minX, display.maxX - rect.width))
        rect.origin.y = max(display.minY, min(rect.minY, display.maxY - rect.height))
        return rect
    }
}

/// Las ventanas de un workspace, de la de más atrás a la de más adelante: subirlas en ese orden rehace cómo se tapaban.
public func backToFront(_ places: [WindowID: FreePlace], in workspace: String) -> [WindowID] {
    places.filter { $0.value.workspace == workspace }.sorted { ($0.value.order, $0.key) > ($1.value.order, $1.key) }.map(\.key)
}
