/// El aviso al prender el tiling con ventanas flotando, que no se acomodan. `apps` lleva una entrada por ventana; `nil` si no hay.
public func floatingNotice(apps: [String]) -> String? {
    guard !apps.isEmpty else { return nil }
    var names: [String] = []
    for app in apps where !names.contains(app) { names.append(app) }
    let count = apps.count == 1 ? "1 ventana flotando" : "\(apps.count) ventanas flotando"
    return "\(count): \(names.joined(separator: ", "))\n⌃⌘G acomoda la que tiene el foco"
}
