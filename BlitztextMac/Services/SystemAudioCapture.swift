import AVFoundation
import CoreAudio
import OSLog

private let systemAudioLogger = Logger(subsystem: "app.blitztext.mac", category: "SystemAudio")

/// Records what the Mac plays, e.g. the other side of an online call, through a Core
/// Audio tap. macOS asks for "System Audio Recording" the first time; without that
/// permission the tap delivers silence instead of an error, so `peak` tells whether
/// anything arrived.
///
/// The tap runs inside an aggregate device clocked by an output device. When the Mac's
/// output changes mid-call (a Bluetooth headset connects after the call started), the tap
/// follows it at once. When the device goes away without that (headphones unplugged,
/// Bluetooth gone), sound stops arriving; a watchdog then moves the tap to the current
/// output. Either way the gap is filled with silence, so the file stays in step with the
/// microphone.
///
/// Start, stop and the watchdog run on the main thread: creating the aggregate device waits
/// for a Core Audio notification on the main run loop, so the main thread must not wait for
/// another queue meanwhile.
@available(macOS 14.2, *)
final class SystemAudioCapture {
    struct Failure: LocalizedError {
        let step: String
        let status: OSStatus
        var errorDescription: String? { "Systemton: \(step) fehlgeschlagen (\(status))." }
    }

    /// No sound for this long means the clocking device stopped.
    static let silenceBeforeRestart: TimeInterval = 2

    /// Loudest sample so far, 0...1.
    private(set) var peak: Float = 0
    /// Set by `stop`: the file is shorter or longer than the time recorded, e.g. sound that
    /// arrived at another rate than its format said (a Bluetooth headset in call mode wrote a
    /// meeting at double speed). Nil when it matches.
    private(set) var lengthMismatch: (file: TimeInterval, recorded: TimeInterval)?
    /// Set by `stop`: Core Audio called, but no buffer could be used (nothing was written).
    private(set) var deliveredNothingUsable = false
    /// Set by `stop`: while one output device was in use, the sound came at another pace
    /// than the time passed. Silence filled in on a device change can hide that from
    /// `lengthMismatch`, so each device is checked on its own.
    private(set) var paceMismatch = false
    private(set) var format: AVAudioFormat?
    /// Also receives the sound for live notes. Set before `start`.
    var liveBuffer: LiveAudioBuffer?
    /// The output device went away and the capture moved to the current one: nil when that
    /// worked, otherwise why not (it keeps trying). Called on the main thread.
    var onOutputChange: ((Error?) -> Void)?

    // Touched only on the main thread.
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var tapUUID = UUID()
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var watchdog: DispatchSourceTimer?
    private var restartFailed = false
    /// The device that clocks the tap now.
    private var outputUID: String?
    /// Follows the Mac's default output; nil when the caller fixed the device.
    private var outputListener: AudioObjectPropertyListenerBlock?

    // Touched only on `queue`, where Core Audio delivers the sound.
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var isPaused = false
    private var lastDelivery = Date()
    private var startedAt = Date()
    private var pausedSince: Date?
    private var pausedTotal: TimeInterval = 0
    private var framesWritten: AVAudioFramePosition = 0
    /// One output device's run: first and last written tap buffer on the clock without
    /// pauses, and the seconds of file that came in between.
    private var segment: (first: TimeInterval, last: TimeInterval, seconds: TimeInterval)?
    /// Tap buffers that reached the file; silence filled in does not count.
    private var tapWrites = 0
    private var fillsGap = false
    /// For the stop log: what Core Audio handed over, before any conversion, and what went missing.
    private var rawFrames: AVAudioFramePosition = 0
    private var rawBuffers = 0
    private var droppedBuffers = 0
    /// The aggregate input stream that carries the tap (main thread).
    private var tapStream: TapStream?
    private let queue = DispatchQueue(label: "app.blitztext.system-audio")

    /// Taps everything the Mac plays except Blitztext itself, or only `processes`.
    /// `outputUID` is the device that clocks the tap; by default the current output, which
    /// the tap then follows when it changes.
    func start(writingTo url: URL, processes: [AudioObjectID] = [], outputUID: String? = nil) throws {
        dispatchPrecondition(condition: .onQueue(.main))
        let description = processes.isEmpty
            ? CATapDescription(stereoGlobalTapButExcludeProcesses: AudioProcesses.own.map { [$0] } ?? [])
            : CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = "Blitztext"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tapID), "Tap anlegen")
        tapUUID = description.uuid

        let format = try tapFormat()
        self.format = format
        // The device is not running yet, so nothing else touches these now.
        file = try AVAudioFile(
            forWriting: url,
            settings: format.settings,
            commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        // The first time, macOS holds the start until the permission is answered; the gap
        // until the first sound becomes silence, so this track starts with the microphone.
        startedAt = Date()
        fillsGap = true
        paceMismatch = false
        try startDevice(outputUID: outputUID ?? CoreAudioProperty.defaultOutputUID())
        queue.sync { lastDelivery = Date() }
        if outputUID == nil { followDefaultOutput() }

        let watchdog = DispatchSource.makeTimerSource(queue: .main)
        watchdog.schedule(deadline: .now() + 1, repeating: 1)
        watchdog.setEventHandler { [weak self] in self?.checkDelivery() }
        watchdog.resume()
        self.watchdog = watchdog
    }

    /// While paused nothing is written, so the file stays in step with a paused microphone.
    func setPaused(_ paused: Bool) {
        queue.async {
            guard paused != self.isPaused else { return }
            if paused {
                self.pausedSince = Date()
            } else if let pausedSince = self.pausedSince {
                self.pausedTotal += Date().timeIntervalSince(pausedSince)
                self.pausedSince = nil
            }
            self.isPaused = paused
        }
    }

    func stop() {
        dispatchPrecondition(condition: .onQueue(.main))
        let stoppedAt = Date()
        watchdog?.cancel()
        watchdog = nil
        stopFollowingDefaultOutput()
        stopDevice()
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        tapID = AudioObjectID(kAudioObjectUnknown)
        lengthMismatch = queue.sync {
            defer { file = nil }
            guard let file else { return nil }
            deliveredNothingUsable = tapWrites == 0 && droppedBuffers > 0
            let openPause = pausedSince.map { stoppedAt.timeIntervalSince($0) } ?? 0
            let recorded = stoppedAt.timeIntervalSince(startedAt) - pausedTotal - openPause
            let written = Double(framesWritten) / file.processingFormat.sampleRate
            systemAudioLogger.notice("Stop: file \(written, format: .fixed(precision: 2)) s, recorded \(recorded, format: .fixed(precision: 2)) s, raw frames \(self.rawFrames), buffers \(self.rawBuffers), dropped \(self.droppedBuffers)")
            // A few seconds either way: startup and the last buffers; a wrong rate is far off.
            guard abs(written - recorded) > max(3, recorded * 0.05) else { return nil }
            systemAudioLogger.error("Length mismatch: file \(written, format: .fixed(precision: 2)) s, recorded \(recorded, format: .fixed(precision: 2)) s")
            return (written, recorded)
        }
    }

    #if DEBUG
    /// Stops the device without telling anyone, as when headphones are unplugged.
    func simulateOutputLoss() {
        dispatchPrecondition(condition: .onQueue(.main))
        if aggregateID != kAudioObjectUnknown { AudioDeviceStop(aggregateID, procID) }
    }
    #endif

    // MARK: - Device, on the main thread

    /// The tap only delivers audio inside an aggregate device; the output device gives that
    /// device its clock.
    private func startDevice(outputUID: String) throws {
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Blitztext Systemton",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tapUUID.uuidString],
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateID), "Ger\u{00E4}t anlegen")
        let tap = try tapFormat()
        systemAudioLogger.info("Device on output \(outputUID, privacy: .public), tap format \(Self.describe(tap.streamDescription.pointee), privacy: .public)")
        // The IOProc gets the clock device's own inputs too (6 channels on built-in speakers),
        // and the tap at the aggregate's rate, not always the tap format's (24 kHz with a
        // Bluetooth headset in call mode).
        let stream = try Self.tapStream(in: aggregateID, channels: tap.channelCount)
        // A Bluetooth headset in call mode runs at 24 kHz while the stream still says 48 kHz;
        // the frames come at the device's rate.
        var description = stream.description
        description.mSampleRate = stream.rate
        guard let format = AVAudioFormat(streamDescription: &description) else {
            throw Failure(step: "Tonspur lesen", status: kAudioHardwareUnspecifiedError)
        }
        tapStream = stream
        systemAudioLogger.notice("Tap stream \(stream.index) of \(stream.count): \(Self.describe(stream.description), privacy: .public), using \(stream.rate) Hz")
        queue.sync {
            converter = nil
            segment = nil
        }
        let index = stream.index
        try check(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { [weak self] _, input, _, _, _ in
            self?.deliver(input, streamIndex: index, format: format)
        }, "Aufnahme vorbereiten")
        try check(AudioDeviceStart(aggregateID, procID), "Aufnahme starten")
        self.outputUID = outputUID
    }

    struct TapStream: Equatable {
        let index: Int
        let count: Int
        let description: AudioStreamBasicDescription
        /// The rate the frames really come at.
        let rate: Float64

        static func == (lhs: TapStream, rhs: TapStream) -> Bool {
            lhs.index == rhs.index && lhs.count == rhs.count && lhs.rate == rhs.rate
                && lhs.description.mSampleRate == rhs.description.mSampleRate
                && lhs.description.mChannelsPerFrame == rhs.description.mChannelsPerFrame
                && lhs.description.mFormatFlags == rhs.description.mFormatFlags
                && lhs.description.mBytesPerFrame == rhs.description.mBytesPerFrame
        }
    }

    /// The one aggregate input stream laid out like the tap: interleaved 32-bit float with the
    /// tap's channel count; the rate may differ. No documented property names the tap's
    /// stream, and the order is not specified, so anything but exactly one match fails
    /// rather than risking a microphone recorded as the other people.
    private static func tapStream(in aggregate: AudioObjectID, channels: AVAudioChannelCount) throws -> TapStream {
        let streams = CoreAudioProperty.objectList(aggregate, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var nominal: Float64 = 0
        let nominalStatus = CoreAudioProperty.read(aggregate, kAudioDevicePropertyNominalSampleRate, into: &nominal)
        let matches = streams.enumerated().compactMap { index, stream -> TapStream? in
            var description = AudioStreamBasicDescription()
            guard CoreAudioProperty.read(stream, kAudioStreamPropertyVirtualFormat, into: &description) == noErr,
                  description.mFormatID == kAudioFormatLinearPCM,
                  description.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  description.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0,
                  description.mBitsPerChannel == 32,
                  description.mChannelsPerFrame == channels,
                  description.mBytesPerFrame == 4 * channels,
                  description.mSampleRate > 0 else { return nil }
            let rate = SystemAudioPace.effectiveRate(stream: description.mSampleRate, device: nominalStatus == noErr ? nominal : nil)
            return TapStream(index: index, count: streams.count, description: description, rate: rate)
        }
        guard matches.count == 1, let match = matches.first else {
            systemAudioLogger.error("Tap stream: \(matches.count) matches among \(streams.count) input streams")
            throw Failure(step: "Tonspur finden (\(matches.count) von \(streams.count))", status: kAudioHardwareUnspecifiedError)
        }
        return match
    }

    private static func describe(_ description: AudioStreamBasicDescription) -> String {
        "\(description.mSampleRate) Hz \(description.mChannelsPerFrame) ch \(description.mBitsPerChannel) bit flags \(description.mFormatFlags) bytes/frame \(description.mBytesPerFrame)"
    }

    private func stopDevice() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
        }
        queue.sync { closeSegment() }
        procID = nil
        aggregateID = AudioObjectID(kAudioObjectUnknown)
        outputUID = nil
        tapStream = nil
    }

    /// A device that stays (the built-in speakers when a headset connects) keeps delivering,
    /// so the watchdog would never notice; the default output says where the sound goes now.
    private func followDefaultOutput() {
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.defaultOutputChanged()
        }
        var address = CoreAudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, .main, listener
        )
        guard status == noErr else { return }
        outputListener = listener
        // The output may have changed between reading it for the device and listening, e.g.
        // while macOS held the start for the permission.
        defaultOutputChanged()
    }

    private func stopFollowingDefaultOutput() {
        guard let listener = outputListener else { return }
        var address = CoreAudioProperty.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, .main, listener
        )
        outputListener = nil
    }

    private func defaultOutputChanged() {
        guard tapID != kAudioObjectUnknown,
              let uid = try? CoreAudioProperty.defaultOutputUID(),
              uid != outputUID else { return }
        moveToOutput(uid)
    }

    private func tapFormat() throws -> AVAudioFormat {
        var streamDescription = AudioStreamBasicDescription()
        try check(CoreAudioProperty.read(tapID, kAudioTapPropertyFormat, into: &streamDescription), "Format lesen")
        guard let format = AVAudioFormat(streamDescription: &streamDescription) else {
            throw Failure(step: "Format lesen", status: kAudioHardwareUnspecifiedError)
        }
        return format
    }

    /// Core Audio calls even when nothing plays, with silence; no call at all means the
    /// device stopped.
    private func checkDelivery() {
        // Same device, new layout: a headset switching to call mode, or an input added in front.
        if aggregateID != kAudioObjectUnknown, let current = tapStream, let channels = format?.channelCount {
            let now = try? Self.tapStream(in: aggregateID, channels: channels)
            if now != current {
                systemAudioLogger.notice("Tap stream changed: \(now.map { "\($0.index) of \($0.count), \(Self.describe($0.description))" } ?? "none", privacy: .public)")
                moveToOutput(outputUID)
                return
            }
        }
        let silentFor = queue.sync { Date().timeIntervalSince(lastDelivery) }
        guard silentFor > Self.silenceBeforeRestart, tapID != kAudioObjectUnknown else { return }
        moveToOutput(nil)
    }

    /// Rebuilds the device on `uid`, or on the current output.
    private func moveToOutput(_ uid: String?) {
        stopDevice()
        queue.sync { fillsGap = true }
        do {
            try startDevice(outputUID: uid ?? CoreAudioProperty.defaultOutputUID())
            restartFailed = false
            report(nil)
        } catch {
            stopDevice()
            // Once per loss; the next tries are quiet.
            if !restartFailed { report(error) }
            restartFailed = true
        }
        queue.sync { lastDelivery = Date() }
    }

    private func report(_ error: Error?) {
        onOutputChange?(error)
    }

    // MARK: - Sound, on `queue`

    private func deliver(_ input: UnsafePointer<AudioBufferList>, streamIndex: Int, format: AVAudioFormat) {
        lastDelivery = Date()
        guard !isPaused, let file else { return }
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        guard streamIndex < buffers.count, buffers[streamIndex].mData != nil,
              buffers[streamIndex].mNumberChannels == format.channelCount,
              bytesPerFrame > 0, buffers[streamIndex].mDataByteSize > 0,
              Int(buffers[streamIndex].mDataByteSize) % bytesPerFrame == 0 else {
            droppedBuffers += 1
            return
        }
        var single = AudioBufferList(mNumberBuffers: 1, mBuffers: buffers[streamIndex])
        withUnsafePointer(to: &single) { write(tapBuffer: $0, format: format, to: file) }
    }

    /// One buffer of the tap, valid only during this call.
    private func write(tapBuffer input: UnsafePointer<AudioBufferList>, format: AVAudioFormat, to file: AVAudioFile) {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
              buffer.frameLength > 0 else {
            droppedBuffers += 1
            return
        }
        rawFrames += AVAudioFramePosition(buffer.frameLength)
        rawBuffers += 1
        if let samples = buffer.floatChannelData?[0] {
            let count = Int(buffer.frameLength) * (format.isInterleaved ? Int(format.channelCount) : 1)
            for index in 0..<count { peak = max(peak, abs(samples[index])) }
        }
        guard let output = converted(buffer, to: file.processingFormat) else {
            droppedBuffers += 1
            return
        }
        if fillsGap {
            fillsGap = false
            writeSilence(before: output.frameLength, to: file)
        }
        guard write(output, to: file) else { return }
        tapWrites += 1
        // The first buffer's sound lies before its callback; it starts the clock.
        let now = Date().timeIntervalSince(startedAt) - pausedTotal
        if var current = segment {
            current.last = now
            current.seconds += Double(output.frameLength) / file.processingFormat.sampleRate
            segment = current
        } else {
            segment = (now, now, 0)
        }
    }

    /// On `queue`, once the device is stopped.
    private func closeSegment() {
        defer { segment = nil }
        guard let segment else { return }
        let active = segment.last - segment.first
        systemAudioLogger.notice("Segment: \(segment.seconds, format: .fixed(precision: 2)) s of sound in \(active, format: .fixed(precision: 2)) s")
        if SystemAudioPace.mismatch(written: segment.seconds, active: active) {
            systemAudioLogger.error("Pace mismatch: \(segment.seconds, format: .fixed(precision: 2)) s of sound in \(active, format: .fixed(precision: 2)) s")
            paceMismatch = true
        }
    }

    @discardableResult
    private func write(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) -> Bool {
        guard (try? file.write(from: buffer)) != nil else {
            droppedBuffers += 1
            return false
        }
        framesWritten += AVAudioFramePosition(buffer.frameLength)
        liveBuffer?.append(buffer)
        return true
    }

    /// Silence for the time without sound (waiting for the permission, or after the output
    /// changed), measured on the clock and without pauses, up to the buffer that arrives now.
    private func writeSilence(before frames: AVAudioFrameCount, to file: AVAudioFile) {
        let rate = file.processingFormat.sampleRate
        let recorded = Date().timeIntervalSince(startedAt) - pausedTotal
        var missing = AVAudioFramePosition(recorded * rate) - AVAudioFramePosition(frames) - framesWritten
        guard missing > AVAudioFramePosition(rate / 10),
              let silence = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate)) else { return }
        silence.frameLength = silence.frameCapacity
        for channel in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
            if let data = channel.mData { memset(data, 0, Int(channel.mDataByteSize)) }
        }
        while missing > 0 {
            silence.frameLength = AVAudioFrameCount(min(AVAudioFramePosition(silence.frameCapacity), missing))
            write(silence, to: file)
            missing -= AVAudioFramePosition(silence.frameLength)
        }
    }

    /// The tap's format can change with the new output device; the file keeps the first one.
    private func converted(_ buffer: AVAudioPCMBuffer, to target: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard buffer.format != target else { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: target)
        }
        guard let converter,
              let output = AVAudioPCMBuffer(
                  pcmFormat: target,
                  frameCapacity: AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 64
              ) else { return nil }
        var handedOver = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if handedOver {
                status.pointee = .noDataNow
                return nil
            }
            handedOver = true
            status.pointee = .haveData
            return buffer
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw Failure(step: step, status: status) }
    }
}

/// Apps that use audio right now, e.g. to notice that a call app has the microphone open.
@available(macOS 14.2, *)
enum AudioProcesses {
    struct Process {
        let id: AudioObjectID
        let bundleID: String
        let isRunningInput: Bool
        let isRunningOutput: Bool
    }

    static var own: AudioObjectID? {
        var pid = ProcessInfo.processInfo.processIdentifier
        var object = AudioObjectID(kAudioObjectUnknown)
        var address = CoreAudioProperty.address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func all() -> [Process] {
        CoreAudioProperty.objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
            .map { id in
                Process(
                    id: id,
                    bundleID: CoreAudioProperty.string(id, kAudioProcessPropertyBundleID) ?? "?",
                    isRunningInput: CoreAudioProperty.flag(id, kAudioProcessPropertyIsRunningInput),
                    isRunningOutput: CoreAudioProperty.flag(id, kAudioProcessPropertyIsRunningOutput)
                )
            }
    }
}

/// Small readers for Core Audio object properties.
enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    static func read<Value>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, into value: inout Value) -> OSStatus {
        var address = address(selector)
        var size = UInt32(MemoryLayout<Value>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
    }

    static func flag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var value: UInt32 = 0
        return read(object, selector, into: &value) == noErr && value != 0
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        guard read(object, selector, into: &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func objectList(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> [AudioObjectID] {
        var address = address(selector)
        address.mScope = scope
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        let status = read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, into: &device)
        guard status == noErr, let uid = string(device, kAudioDevicePropertyDeviceUID) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Kein Ausgabegerät gefunden.",
            ])
        }
        return uid
    }
}
