import Foundation

/// Pure rules for the Mac's sound: what rate its frames really have, and when a device's
/// sound came at the wrong pace.
enum SystemAudioPace {
    /// The stream's rate, except for the one case measured so far: a Bluetooth headset in
    /// call mode, stream 48 kHz, device and frames 24 kHz. Other pairs (96/48 kHz
    /// interfaces, 8 or 16 kHz headsets) keep the stream's rate until measured.
    static func effectiveRate(stream: Float64, device: Float64?) -> Float64 {
        stream == 48_000 && device == 24_000 ? 24_000 : stream
    }

    /// Whether one device's sound came at another pace than the time it ran: a wrong rate
    /// is off by half or more, start and stop by a buffer or two.
    static func mismatch(written: TimeInterval, active: TimeInterval) -> Bool {
        active >= 5 && abs(written - active) > max(2, active * 0.1)
    }
}
