import CoreGraphics
import Foundation

/// scrcpy 4 control messages. Positions refer to the last displayed video
/// frame, so a touch during a rotation is ignored if its dimensions are stale.
extension AndroidEmulator {
    func touch(_ phase: SimulatorInput.Phase, at point: CGPoint, second: CGPoint?, edge: SimulatorInput.Edge) {
        func finger(_ id: UInt64, _ point: CGPoint) {
            let action: UInt8 = switch phase { case .began: 0; case .moved: 2; case .ended: 1 }
            var message = Data([2, action])
            message.appendBigEndian(id)
            message.appendBigEndian(UInt32(min(max(point.x * pixels.width, 0), pixels.width - 1)))
            message.appendBigEndian(UInt32(min(max(point.y * pixels.height, 0), pixels.height - 1)))
            message.appendBigEndian(UInt16(pixels.width))
            message.appendBigEndian(UInt16(pixels.height))
            message.appendBigEndian(UInt16(phase == .ended ? 0 : 0xffff))
            message.appendBigEndian(UInt64(0)) // No mouse buttons.
            stream?.send(message)
        }
        finger(0, point)
        if let second { finger(1, second) }
    }

    func paste(_ text: String) throws {
        let data = Data(text.utf8)
        guard data.count <= 262_144 - 14 else { throw SimulatorError("Paste less than 256 KB at once.") }
        var message = Data([9])
        message.appendBigEndian(UInt64(0)) // No clipboard acknowledgement requested.
        message.append(1) // Paste after setting the clipboard.
        message.appendBigEndian(UInt32(data.count))
        message.append(data)
        stream?.send(message)
    }

    enum Navigation: UInt32 { case back = 4, recents = 187 }

    func navigate(_ key: Navigation) {
        sendKey(key.rawValue, down: true)
        sendKey(key.rawValue, down: false)
    }

    func press(_ button: SimulatorInput.Button, down: Bool) {
        let code: UInt32
        switch button {
        case .home: code = 3
        case .lock: code = 26
        case .volumeUp: code = 24
        case .volumeDown: code = 25
        case .siri, .usage: return
        }
        sendKey(code, down: down)
    }

    func press(_ button: SimulatorInput.Button, hold: TimeInterval) {
        press(button, down: true)
        press(button, down: false)
    }

    /// Map USB keyboard usages to Android KeyEvent codes. Command shortcuts
    /// on the Mac use Control on Android.
    func key(_ usage: UInt32, down: Bool) {
        let code: UInt32?
        switch usage {
        case 0x04...0x1d: code = usage - 0x04 + 29
        case 0x1e...0x26: code = usage - 0x1e + 8
        case 0x3a...0x45: code = usage - 0x3a + 131
        case 0x59...0x61: code = usage - 0x59 + 145
        default: code = Self.keys[usage]
        }
        guard let code else { return }
        if let flag = Self.flags[code] {
            if down { modifiers |= flag } else { modifiers &= ~flag }
        }
        sendKey(code, down: down)
    }

    private static let keys: [UInt32: UInt32] = [
        0x27: 7, 0x28: 66, 0x29: 4, 0x2a: 67, 0x2b: 61, 0x2c: 62, // 0, enter, back, delete, tab, space
        0x2d: 69, 0x2e: 70, 0x2f: 71, 0x30: 72, 0x31: 73, 0x33: 74, 0x34: 75,
        0x35: 68, 0x36: 55, 0x37: 56, 0x38: 76, 0x39: 115,
        0x4a: 122, 0x4b: 92, 0x4c: 112, 0x4d: 123, 0x4e: 93,
        0x4f: 22, 0x50: 21, 0x51: 20, 0x52: 19, // right, left, down, up
        0x53: 143, 0x54: 154, 0x55: 155, 0x56: 156, 0x57: 157, 0x58: 160, 0x62: 144, 0x63: 158,
        0xe0: 113, 0xe1: 59, 0xe2: 57, 0xe3: 113, 0xe4: 114, 0xe5: 60, 0xe6: 58, 0xe7: 114,
    ]
    private static let flags: [UInt32: UInt32] = [113: 4096, 114: 4096, 59: 1, 60: 1, 57: 2, 58: 2]

    private func sendKey(_ code: UInt32, down: Bool) {
        var message = Data([0, down ? 0 : 1])
        message.appendBigEndian(code)
        message.appendBigEndian(UInt32(0))
        message.appendBigEndian(modifiers)
        stream?.send(message)
    }
}
