import AppKit

/// El Space visible de un monitor. `frame` y `area` usan las coordenadas de Accesibilidad: origen arriba a la izquierda del monitor principal.
struct DisplaySpace {
    let uuid: String
    let spaceID: Int
    let isFullscreen: Bool
    let frame: CGRect
    let area: CGRect

    var key: String { "\(uuid)#\(spaceID)" }
}

private typealias MainConnectionFn = @convention(c) () -> Int32
private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

/// Funciones privadas del servidor de ventanas: la API pública no dice qué Space muestra cada monitor.
private let mainConnection: MainConnectionFn? = dlsym(rtldDefault, "CGSMainConnectionID").map { unsafeBitCast($0, to: MainConnectionFn.self) }
private let copyManagedDisplaySpaces: CopyManagedDisplaySpacesFn? = dlsym(rtldDefault, "CGSCopyManagedDisplaySpaces").map { unsafeBitCast($0, to: CopyManagedDisplaySpacesFn.self) }

private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
private let copySpacesForWindows: CopySpacesForWindowsFn? = dlsym(rtldDefault, "CGSCopySpacesForWindows").map { unsafeBitCast($0, to: CopySpacesForWindowsFn.self) }

enum Spaces {
    /// El Space donde está una ventana según el servidor de ventanas, o `nil` si no se pudo saber.
    static func space(of window: UInt32) -> Int? {
        guard let mainConnection, let copySpacesForWindows else { return nil }
        let ids = [NSNumber(value: window)] as CFArray
        guard let list = copySpacesForWindows(mainConnection(), 0x7, ids)?.takeRetainedValue() as? [NSNumber] else { return nil }
        return list.first?.intValue
    }

    /// Pide llevar una ventana, también de otra app, a otro Space. Desde macOS 26 la función de antes no hace nada con ventanas
    /// ajenas y hay que usar esta operación privada. Es asíncrona: `space(of:)` dice cuándo llegó.
    static func move(_ window: UInt32, to space: Int) {
        typealias InitFn = @convention(c) (AnyObject, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>?
        let initialize = NSSelectorFromString("initWithWindows:spaceID:")
        let perform = NSSelectorFromString("performWithWMBridgeDelegate")
        guard let type = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation") as? NSObject.Type,
              type.instancesRespond(to: initialize), type.instancesRespond(to: perform),
              let method = class_getMethodImplementation(type, initialize),
              let blank = (type as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let operation = unsafeBitCast(method, to: InitFn.self)(blank, initialize, [NSNumber(value: window)], UInt64(space))?
                  .takeUnretainedValue() else { return }
        _ = operation.perform(perform)
    }

    /// Todos los Spaces que existen, en todos los monitores, y los escritorios de cada monitor en el orden de Mission Control (sin
    /// los de pantalla completa), con el monitor en mayúsculas. Vacíos si no se pudo saber.
    static func managed() -> (live: Set<Int>, desktops: [String: [Int]]) {
        guard let mainConnection, let copyManagedDisplaySpaces,
              let list = copyManagedDisplaySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]] else { return ([], [:]) }
        var live = Set<Int>()
        var desktops: [String: [Int]] = [:]
        for display in list {
            let ident = (display["Display Identifier"] as? String)?.uppercased() ?? "MAIN"
            for space in (display["Spaces"] as? [[String: Any]]) ?? [] {
                guard let id = (space["ManagedSpaceID"] as? Int) ?? (space["id64"] as? Int) else { continue }
                live.insert(id)
                if (space["type"] as? Int) != 4 { desktops[ident, default: []].append(id) }
            }
        }
        return (live, desktops)
    }

    static func current() -> [DisplaySpace] {
        var byDisplay: [String: (id: Int, fullscreen: Bool)] = [:]
        if let mainConnection, let copyManagedDisplaySpaces,
           let list = copyManagedDisplaySpaces(mainConnection())?.takeRetainedValue() as? [[String: Any]] {
            for display in list {
                guard let ident = display["Display Identifier"] as? String,
                      let space = display["Current Space"] as? [String: Any] else { continue }
                let id = (space["ManagedSpaceID"] as? Int) ?? (space["id64"] as? Int) ?? 0
                byDisplay[ident.uppercased()] = (id, (space["type"] as? Int) == 4)
            }
        }
        return NSScreen.screens.map { screen in
            let uuid = uuidString(screen) ?? "MAIN"
            let entry = byDisplay[uuid.uppercased()] ?? byDisplay["MAIN"] ?? (0, false)
            return DisplaySpace(uuid: uuid, spaceID: entry.id, isFullscreen: entry.fullscreen,
                                frame: flip(screen.frame), area: flip(screen.visibleFrame))
        }
    }

    /// Pasa de las coordenadas de AppKit (origen abajo a la izquierda) a las de Accesibilidad, y viceversa: la cuenta es la misma.
    static func flip(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func uuidString(_ screen: NSScreen) -> String? {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }
}
