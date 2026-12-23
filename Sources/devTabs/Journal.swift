import DevTabsCore
import Foundation

/// La bitácora de actividad: un archivo por día en ~/Library/Logs/devTabs, una línea de JSON por suceso. No sale de esta Mac. Lleva
/// títulos de ventanas, así que sólo el usuario puede leerla, y lo de hace más de 14 días se borra. Se prende y apaga desde el menú.
enum Journal {
    private static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/devTabs")
    private static let setting = "recordActivity"
    private static let daysKept = 14
    private static let queue = DispatchQueue(label: "dev.devtabs.journal", qos: .utility)
    private static var currentDay = ""   // sólo se usa en `queue`

    static var enabled = UserDefaults.standard.object(forKey: setting) as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: setting) }
    }

    static func write(_ event: ActivityEvent) {
        guard enabled else { return }
        queue.async {
            guard let line = try? event.line() else { return }
            let day = name(of: event.time)
            if day != currentDay {
                currentDay = day
                prepare(today: event.time)
            }
            let url = folder.appendingPathComponent(activityFileName(day: day))
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = try? FileHandle(forWritingTo: url) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            try? handle.close()
        }
    }

    /// Espera a que se escriba lo pendiente, antes de salir.
    static func flush() { queue.sync {} }

    private static func prepare(today: Date) {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let limit = Calendar.current.date(byAdding: .day, value: -daysKept, to: today) else { return }
        for file in expiredActivityFiles((try? files.contentsOfDirectory(atPath: folder.path)) ?? [], before: name(of: limit)) {
            try? files.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    private static func name(of date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
