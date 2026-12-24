import Foundation

/// Las últimas distribuciones guardadas y lo que se fue cerrando. Al reiniciar, macOS cierra las apps de a una y avisa casi al
/// final: para entonces varias ventanas ya no están, y lo que hay que recuperar es lo que había antes de que empezara a cerrarlas.
public struct LayoutHistory: Sendable {
    /// Entre dos apps que cierra macOS puede pasar un rato: algunas tardan en salir o preguntan si guardar.
    public static let longestGap: TimeInterval = 30
    private static let lifetime: TimeInterval = 600

    private struct Closing { var app: String, at: Date, wholeApp: Bool }
    private var saved: [(data: Data, at: Date)] = []
    private var closings: [Closing] = []

    public init() {}

    public mutating func save(_ data: Data, at now: Date) {
        saved.append((data, now))
        closings.removeAll { now.timeIntervalSince($0.at) > Self.lifetime }
        // La que valía al empezar el período se queda, aunque se haya guardado antes.
        if let first = saved.lastIndex(where: { now.timeIntervalSince($0.at) > Self.lifetime }) { saved.removeFirst(first) }
    }

    public mutating func windowClosed(of app: String, at now: Date) { closings.append(Closing(app: app, at: now, wholeApp: false)) }
    public mutating func appClosed(_ app: String, at now: Date) { closings.append(Closing(app: app, at: now, wholeApp: true)) }

    /// Cuándo empezó macOS a cerrar las apps: se va hacia atrás desde el aviso mientras no haya un hueco largo entre una y otra.
    /// Una ventana cuenta sólo si su app se cerró enseguida: las que cierra el usuario mientras trabaja no son parte del cierre.
    public func closingStart(notice: Date) -> Date {
        var start = notice
        for app in closings.filter(\.wholeApp).sorted(by: { $0.at > $1.at }) where app.at <= notice {
            guard start.timeIntervalSince(app.at) <= Self.longestGap else { break }
            let windows = closings.filter { !$0.wholeApp && $0.app == app.app && $0.at <= app.at && app.at.timeIntervalSince($0.at) <= Self.longestGap }
            start = min(start, app.at, windows.map(\.at).min() ?? app.at)
        }
        return start
    }

    /// La distribución que valía justo antes de `date`.
    public func layout(before date: Date) -> (data: Data, at: Date)? { saved.last { $0.at < date } }
}
