import AppKit

private typealias ProcessForPIDFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> Int32
private typealias SetFrontProcessFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UInt32, UInt32) -> Int32
private typealias PostEventRecordFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> Int32

private let processForPID: ProcessForPIDFn? = dlsym(rtldDefault, "GetProcessForPID").map { unsafeBitCast($0, to: ProcessForPIDFn.self) }
private let setFrontProcess: SetFrontProcessFn? = dlsym(rtldDefault, "_SLPSSetFrontProcessWithOptions").map { unsafeBitCast($0, to: SetFrontProcessFn.self) }
private let postEventRecord: PostEventRecordFn? = dlsym(rtldDefault, "SLPSPostEventRecordTo").map { unsafeBitCast($0, to: PostEventRecordFn.self) }

/// Activar una app con la API pública trae adelante también la última ventana que tuvo el foco, aunque esté en otro monitor
/// detrás de la pestaña activa de otro stack. El servidor de ventanas permite activar la app con una sola ventana adelante.
enum FrontWindow {
    /// `false` si las funciones privadas no están o el servidor rechazó el pedido.
    static func focus(pid: pid_t, window: UInt32) -> Bool {
        guard let processForPID, let setFrontProcess, let postEventRecord else { return false }
        var psn = ProcessSerialNumber()
        // 0x200: el pedido cuenta como hecho por el usuario.
        guard processForPID(pid, &psn) == 0, setFrontProcess(&psn, window, 0x200) == 0 else { return false }
        // Dos eventos sintéticos hacen de esa ventana la que recibe el teclado (el formato es el que usan yabai y Amethyst).
        for kind: UInt8 in [1, 2] {
            var bytes = [UInt8](repeating: 0, count: 0xf8)
            bytes[0x04] = 0xf8
            bytes[0x08] = kind
            bytes[0x3a] = 0x10
            withUnsafeBytes(of: window) { bytes.replaceSubrange(0x3c..<0x40, with: $0) }
            bytes.replaceSubrange(0x20..<0x30, with: repeatElement(0xff, count: 0x10))
            _ = postEventRecord(&psn, &bytes)
        }
        return true
    }
}
