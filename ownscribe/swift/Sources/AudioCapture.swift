import ScreenCaptureKit
import CoreMedia
import AVFAudio
import CoreGraphics
import Foundation
import AppKit
import CoreAudio
import AudioToolbox
import IOKit.pwr_mgt

// MARK: - Constants

/// Minimum peak amplitude to consider microphone audio "loud" (silence timeout).
private let kMicLoudThreshold: Float = 1e-2
/// Minimum peak amplitude to consider system audio "loud" (silence timeout).
private let kSystemLoudThreshold: Float = 1e-4
/// System audio capture and merge output sample rate (mono float32).
private let kSystemAudioSampleRate: Double = 24000

// MARK: - Live feed

/// Streams 16 kHz mono audio to TeamsWatcher's Live Captions window when the environment
/// variable OWNSCRIBE_LIVE_SOCKET names a Unix socket. Each frame is
/// [source: UInt8 (0 mic, 1 system)][count: UInt32 little-endian][count × Float32].
/// It never holds up capture: conversion is quick and done in the callback, writes happen
/// on their own queue, and frames are dropped if the reader falls behind or goes away.
final class LiveFeed {
    static let shared: LiveFeed? = LiveFeed(path: ProcessInfo.processInfo.environment["OWNSCRIBE_LIVE_SOCKET"])

    enum Source: UInt8 { case mic = 0, system = 1 }

    private let fd: Int32
    private let queue = DispatchQueue(label: "ownscribe.live-feed")
    private var lock = os_unfair_lock()
    private var pending = 0
    private var dead = false
    private var converters: [UInt8: AVAudioConverter] = [:]
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                       channels: 1, interleaved: false)!

    init?(path: String?) {
        guard let path, !path.isEmpty else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            return nil
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            fputs("Live captions: couldn't connect to \(path)\n", stderr)
            close(fd)
            return nil
        }
        self.fd = fd
    }

    func send(_ source: Source, _ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        os_unfair_lock_lock(&lock)
        if dead || pending > 64 {
            os_unfair_lock_unlock(&lock)
            return
        }
        var converter = converters[source.rawValue]
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.downmix = true
            converters[source.rawValue] = converter
        }
        os_unfair_lock_unlock(&lock)
        guard let converter else { return }

        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let samples = out.floatChannelData?[0] else { return }

        var frame = Data(capacity: 5 + Int(out.frameLength) * 4)
        frame.append(source.rawValue)
        var count = UInt32(out.frameLength).littleEndian
        withUnsafeBytes(of: &count) { frame.append(contentsOf: $0) }
        frame.append(UnsafeBufferPointer(start: samples, count: Int(out.frameLength)))

        os_unfair_lock_lock(&lock)
        pending += 1
        os_unfair_lock_unlock(&lock)
        queue.async { [self] in
            let ok = frame.withUnsafeBytes { raw -> Bool in
                var offset = 0
                while offset < raw.count {
                    let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if n <= 0 { return false }
                    offset += n
                }
                return true
            }
            os_unfair_lock_lock(&lock)
            pending -= 1
            if !ok && !dead {
                dead = true
                close(fd)
            }
            os_unfair_lock_unlock(&lock)
        }
    }
}

/// Compute peak amplitude across all channels of float audio data.
func computePeakLevel(in channelData: UnsafePointer<UnsafeMutablePointer<Float>>,
               channels: Int, frames: Int) -> Float {
    var peak: Float = 0
    for ch in 0..<channels {
        for i in 0..<frames {
            let v = abs(channelData[ch][i])
            if v > peak { peak = v }
        }
    }
    return peak
}

// MARK: - Gaps

func secondsBetween(_ start: UInt64, _ end: UInt64) -> Double {
    end > start ? AVAudioTime.seconds(forHostTime: end - start) : 0
}

/// Writes silence, so what's recorded after an input was gone stays at the time it was said.
func writeSilence(frames: Int64, to file: AVAudioFile) throws {
    var left = frames
    while left > 0 {
        let count = AVAudioFrameCount(min(left, 48_000))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count) else { return }
        buffer.frameLength = count
        for part in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            if let data = part.mData { memset(data, 0, Int(part.mDataByteSize)) }
        }
        try file.write(from: buffer)
        left -= Int64(count)
    }
}

// MARK: - Mic Capture via AVAudioEngine

class MicCapture {
    private let engine = AVAudioEngine()
    private var audioFile: AVAudioFile?
    private(set) var startHostTime: UInt64 = 0

    // Fixed processing format of the output file. Every tap buffer is normalised to
    // this before writing, so a mid-stream format change cannot break the writes the
    // way a fixed AVAudioFile did before (Meet flipping the shared input into
    // 3-channel voice-processing mode made every write fail with -50, killing the mic).
    private var fileFormat: AVAudioFormat?
    private var audioConverter: AVAudioConverter?

    // Set when a write/convert failure has been logged; reset on the next successful write
    // so a persistent failure logs once instead of once per tap buffer (~10+/sec). Touched
    // only from writeBuffer on the tap (render) thread, so it needs no locking.
    private var loggedWriteError = false

    // Remembered so an explicitly named device can be re-applied after a route change.
    private var micDeviceName: String?

    // Re-bind the input + reinstall the tap when the audio route changes. The token is
    // kept so stop() can deregister it. isStopping guards a notification already queued
    // on .main behind stop(): the observer is delivered on .main and stop() runs on
    // .main (the SIGINT/SIGTERM sources), so they serialise and the flag alone is enough.
    private var configObserver: NSObjectProtocol?
    private var isStopping = false
    /// Goes up at every route change, so an older retry doesn't add a second tap (that would crash).
    private var restarts = 0

    // Frames written, and whether to fill up with silence first: set while the tap is out,
    // otherwise only used on the tap thread.
    private var framesWritten: Int64 = 0
    private var fillGap = false

    // Mute support — guarded by os_unfair_lock (tap callback is on AVAudioEngine thread)
    private var _isMuted = false
    private var _muteLock = os_unfair_lock_s()

    // Level tracking for silence timeout (mirrors SystemAudioCapture pattern)
    private var _lastLoudTime: UInt64 = DispatchTime.now().uptimeNanoseconds
    private var _lastLoudTimeLock = os_unfair_lock_s()

    var lastLoudTime: UInt64 {
        os_unfair_lock_lock(&_lastLoudTimeLock)
        defer { os_unfair_lock_unlock(&_lastLoudTimeLock) }
        return _lastLoudTime
    }

    var isMuted: Bool {
        os_unfair_lock_lock(&_muteLock)
        defer { os_unfair_lock_unlock(&_muteLock) }
        return _isMuted
    }

    func toggleMute() {
        os_unfair_lock_lock(&_muteLock)
        _isMuted.toggle()
        let muted = _isMuted
        os_unfair_lock_unlock(&_muteLock)
        fputs(muted ? "[MIC_MUTED]\n" : "[MIC_UNMUTED]\n", stderr)
    }

    func start(outputPath: String, deviceName: String?) throws {
        micDeviceName = deviceName
        try applyInputDevice()

        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else {
            throw MicError.noInputAvailable
        }

        let url = URL(fileURLWithPath: outputPath)
        let file = try AVAudioFile(forWriting: url,
                                   settings: format.settings,
                                   commonFormat: .pcmFormatFloat32,
                                   interleaved: true)
        audioFile = file
        fileFormat = file.processingFormat

        guard installMicTap() else {
            throw MicError.noInputAvailable
        }

        // Earbuds plugged in mid-recording, or a conferencing app reconfiguring the
        // shared input format, posts this notification (the engine stops itself first).
        // Rebind + restart so the mic keeps recording instead of silently dying.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in self?.handleConfigChange() }

        try engine.start()
        fputs("Recording microphone audio to \(outputPath)...\n", stderr)
    }

    /// Re-apply the explicitly named input device, if one was requested. When no device
    /// was named the engine follows the system default input — which is exactly what
    /// makes "switch to earbuds mid-recording" work, so we deliberately do nothing.
    private func applyInputDevice() throws {
        guard let name = micDeviceName else { return }
        // audioUnit can be nil while the node is in flux during a route change; treat
        // that as "cannot set device" rather than force-unwrapping into a crash.
        guard let audioUnit = engine.inputNode.audioUnit else {
            throw MicError.cannotSetDevice(name)
        }
        let deviceID = try findInputDevice(named: name)
        var id = deviceID
        let err = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0,
            &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        if err != noErr {
            throw MicError.cannotSetDevice(name)
        }
    }

    /// Install the capture tap using the input node's current format. Returns false if
    /// no input is available yet (sample rate 0), e.g. mid-route-change.
    @discardableResult
    private func installMicTap() -> Bool {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return false }

        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
            guard let self else { return }
            if self.startHostTime == 0 {
                self.startHostTime = time.hostTime
            }
            let muted = self.isMuted
            if muted, let channelData = buffer.floatChannelData {
                let channels = Int(buffer.format.channelCount)
                let frames = Int(buffer.frameLength)
                for ch in 0..<channels {
                    memset(channelData[ch], 0, frames * MemoryLayout<Float>.size)
                }
            }
            // Track peak level for silence timeout (muted mic = silence)
            if !muted, let channelData = buffer.floatChannelData {
                let peak = computePeakLevel(in: channelData,
                                     channels: Int(buffer.format.channelCount),
                                     frames: Int(buffer.frameLength))
                if peak > kMicLoudThreshold {
                    os_unfair_lock_lock(&self._lastLoudTimeLock)
                    self._lastLoudTime = DispatchTime.now().uptimeNanoseconds
                    os_unfair_lock_unlock(&self._lastLoudTimeLock)
                }
            }
            if self.fillGap {
                self.fillGap = false
                self.writeGap(until: time.isHostTimeValid ? time.hostTime : mach_absolute_time())
            }
            self.writeBuffer(buffer)
            LiveFeed.shared?.send(.mic, buffer)
        }
        return true
    }

    /// The input was gone for a moment (earbuds plugged in): silence up to now, so the
    /// microphone's track stays in step with the call's.
    private func writeGap(until now: UInt64) {
        guard let audioFile, let fileFormat, startHostTime != 0 else { return }
        let missing = Int64(secondsBetween(startHostTime, now) * fileFormat.sampleRate) - framesWritten
        guard missing > Int64(fileFormat.sampleRate / 20) else { return }
        do {
            try writeSilence(frames: missing, to: audioFile)
            framesWritten += missing
        } catch {
            logWriteErrorOnce("Mic write error: \(error)")
        }
    }

    /// Write a tap buffer to the file, converting to the file's fixed format whenever
    /// the incoming format differs (Meet voice-processing mode, or a new device with a
    /// different sample rate or channel count). The fast path — unchanged format —
    /// writes directly, exactly as the original code did. On a sample-rate change the
    /// converter is rebuilt; any sub-buffer of tail samples left inside the old
    /// converter is dropped (sub-10ms, inaudible for transcription).
    private func writeBuffer(_ buffer: AVAudioPCMBuffer) {
        guard let audioFile, let fileFormat else { return }
        do {
            if buffer.format == fileFormat {
                try audioFile.write(from: buffer)
                framesWritten += Int64(buffer.frameLength)
                loggedWriteError = false
                return
            }
            if audioConverter?.inputFormat != buffer.format {
                audioConverter = AVAudioConverter(from: buffer.format, to: fileFormat)
            }
            guard let converter = audioConverter else {
                logWriteErrorOnce("Mic convert error: converter unavailable for format \(buffer.format)")
                return
            }
            let ratio = fileFormat.sampleRate / buffer.format.sampleRate
            let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 16
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: fileFormat,
                                                   frameCapacity: capacity) else { return }
            var fed = false
            var convError: NSError?
            let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
                if fed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                fed = true
                outStatus.pointee = .haveData
                return buffer
            }
            if status == .error || convError != nil {
                logWriteErrorOnce("Mic convert error: \(convError?.description ?? "unknown")")
                return
            }
            if outBuffer.frameLength > 0 {
                try audioFile.write(from: outBuffer)
                framesWritten += Int64(outBuffer.frameLength)
                loggedWriteError = false
            }
        } catch {
            logWriteErrorOnce("Mic write error: \(error)")
        }
    }

    /// Log a recurring write/convert failure only once until the next successful write, so a
    /// persistent bad state (e.g. an unconvertible format) doesn't flood stderr at the tap
    /// rate. Reset by writeBuffer on every successful write. Render-thread only — no locking.
    private func logWriteErrorOnce(_ message: String) {
        guard !loggedWriteError else { return }
        loggedWriteError = true
        fputs(message + "\n", stderr)
    }

    /// Rebind the input and reinstall the tap after an audio route change. Runs on
    /// .main, so it never overlaps stop(); removeTap quiesces the render thread before
    /// we touch the tap, and the file/converter stay valid across the swap.
    ///
    /// If the input drops out for a moment during a device switch (e.g. plugging in earbuds),
    /// the gap is filled with silence when it's back. The common conferencing-app case
    /// reconfigures only the *format*, not the device, so the converter absorbs it.
    private func handleConfigChange() {
        guard !isStopping else { return }
        fputs("Mic reconfigure: audio route changed; rebinding microphone input.\n", stderr)
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        fillGap = true
        restarts += 1
        do {
            try applyInputDevice()  // re-pin a named device; no-op when following default
        } catch {
            fputs("Mic reconfigure: \(error) — falling back to default input.\n", stderr)
        }
        reinstallAndStart()
    }

    /// Reinstall the tap and restart the engine. If the input isn't ready yet (sample rate 0
    /// while a route is still settling) or the engine won't start, try again on .main for as
    /// long as the recording runs, rather than relying on another notification arriving: one
    /// bad moment must not lose your side of the rest of the call.
    private func reinstallAndStart(attempt: Int = 0) {
        guard !isStopping else { return }
        if installMicTap() {
            do {
                try engine.start()
                if attempt > 0 { fputs("Mic reconfigure: recording the microphone again.\n", stderr) }
                return
            } catch {
                engine.inputNode.removeTap(onBus: 0)
                if attempt == 0 { fputs("Mic reconfigure: failed to restart engine: \(error)\n", stderr) }
            }
        }
        if attempt == 20 {
            fputs("Mic reconfigure: input did not return after 5 seconds; still trying.\n", stderr)
        }
        let mine = restarts
        DispatchQueue.main.asyncAfter(deadline: .now() + (attempt < 20 ? 0.25 : 5)) { [weak self] in
            guard let self, self.restarts == mine else { return }
            self.reinstallAndStart(attempt: attempt + 1)
        }
    }

    func stop() {
        isStopping = true
        if let token = configObserver {
            NotificationCenter.default.removeObserver(token)
            configObserver = nil
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        audioFile = nil
    }

    enum MicError: Error, CustomStringConvertible {
        case deviceNotFound(String)
        case cannotSetDevice(String)
        case noInputAvailable

        var description: String {
            switch self {
            case .deviceNotFound(let n): return "Input device not found: \(n)"
            case .cannotSetDevice(let n): return "Cannot set input device: \(n)"
            case .noInputAvailable: return "No audio input available (sample rate is 0)"
            }
        }
    }
}

/// Find an input audio device by name, returning its AudioDeviceID.
func findInputDevice(named name: String) throws -> AudioDeviceID {
    var propAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    var dataSize: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                    &propAddress, 0, nil, &dataSize)
    let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
    var devices = [AudioDeviceID](repeating: 0, count: deviceCount)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                &propAddress, 0, nil, &dataSize, &devices)

    for deviceID in devices {
        // Get device name
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cfNameRef: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(deviceID, &nameAddr, 0, nil, &nameSize, &cfNameRef)
        let deviceName = cfNameRef?.takeRetainedValue() as String? ?? "(unknown)"

        // Check input channel count
        var inputAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var bufSize: UInt32 = 0
        AudioObjectGetPropertyDataSize(deviceID, &inputAddr, 0, nil, &bufSize)
        if bufSize > 0 {
            let bufferList = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: 1)
            defer { bufferList.deallocate() }
            AudioObjectGetPropertyData(deviceID, &inputAddr, 0, nil, &bufSize, bufferList)
            let inputChannels = UnsafeMutableAudioBufferListPointer(bufferList)
                .reduce(0) { $0 + Int($1.mNumberChannels) }
            if inputChannels > 0 && deviceName.lowercased().contains(name.lowercased()) {
                return deviceID
            }
        }
    }
    throw MicCapture.MicError.deviceNotFound(name)
}

// MARK: - System Audio Capture via ScreenCaptureKit

class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, SCContentSharingPickerObserver {
    private var stream: SCStream?
    private var audioFile: AVAudioFile?
    private var audioConverter: AVAudioConverter?
    private let captureQueue = DispatchQueue(label: "com.ownscribe.audioCapture", qos: .userInitiated)

    private let outputPath: String

    // Timestamp for sync alignment
    private(set) var startHostTime: UInt64 = 0

    // The stream ends by itself when, say, the monitor it was started on is unplugged. It's
    // started again then, into the same file.
    private let stateLock = NSLock()
    private var stopping = false
    private var restarting = false
    private var pickedFilter: SCContentFilter?
    private var fillGap = false  // captureQueue
    private var loggedWriteError = false  // captureQueue

    // Silence detection
    private var peakLevel: Float = 0.0
    private var totalFrames: Int64 = 0
    private var silenceChecked: Bool = false
    private var silenceWarned: Bool = false

    // Silence timeout auto-stop
    var silenceTimeout: TimeInterval = 0  // seconds; 0 = disabled
    var onSilenceTimeout: (() -> Void)?
    var micCapture: MicCapture?  // checked by silence timer
    private var lastLoudTime: UInt64 = DispatchTime.now().uptimeNanoseconds
    private var lastLoudTimeLock = os_unfair_lock_s()
    private var silenceTimer: DispatchSourceTimer?

    // Power assertion to prevent display sleep during capture
    private var powerAssertionID: IOPMAssertionID = IOPMAssertionID(kIOPMNullAssertionID)

    // Picker continuation
    private var startContinuation: CheckedContinuation<Void, Error>?

    init(outputPath: String) {
        self.outputPath = outputPath
        super.init()
    }

    var captureModeAll: Bool = false
    /// Bundle-ID prefixes of the apps to capture (e.g. "com.microsoft.teams").
    /// Empty = capture all system audio.
    var appBundlePrefixes: [String] = []

    func start() async throws {
        if captureModeAll {
            let filter = try await allAudioFilter()
            try await self.beginCapture(with: filter)
        } else {
            let picker = SCContentSharingPicker.shared
            var pickerConfig = SCContentSharingPickerConfiguration()
            pickerConfig.allowedPickerModes = [.singleWindow, .singleDisplay, .singleApplication]
            picker.defaultConfiguration = pickerConfig
            picker.add(self)
            picker.isActive = true
            picker.present()

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.startContinuation = continuation
            }
        }
    }

    /// Everything the apps to capture play (or the whole Mac), as things are now.
    private func allAudioFilter() async throws -> SCContentFilter {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw CaptureError.noDisplay
        }
        var filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        if !appBundlePrefixes.isEmpty {
            let matches = content.applications.filter { app in
                appBundlePrefixes.contains { app.bundleIdentifier.hasPrefix($0) }
            }
            if matches.isEmpty {
                fputs("Warning: no running app matches \(appBundlePrefixes.joined(separator: ", ")); capturing all system audio.\n", stderr)
            } else {
                let ids = matches.map { $0.bundleIdentifier }.joined(separator: ", ")
                fputs("Capturing audio from: \(ids)\n", stderr)
                filter = SCContentFilter(display: display, including: matches, exceptingWindows: [])
            }
        }
        return filter
    }

    // MARK: - SCContentSharingPickerObserver

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        Task {
            do {
                try await self.beginCapture(with: filter)
                self.startContinuation?.resume()
                self.startContinuation = nil
            } catch {
                self.startContinuation?.resume(throwing: error)
                self.startContinuation = nil
            }
        }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        fputs("Content picker cancelled.\n", stderr)
        exit(0)
    }

    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        self.startContinuation?.resume(throwing: error)
        self.startContinuation = nil
    }

    // MARK: - Begin Capture

    private func openStream(with filter: SCContentFilter) async throws {
        // Configure stream (audio only, minimal video)
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(kSystemAudioSampleRate)
        config.channelCount = 1
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.showsCursor = false

        // Create and start stream
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: captureQueue)
        try await stream.startCapture()
        if !adopt(stream) {  // stopped in the meantime
            try? await stream.stopCapture()
        }
    }

    /// Makes *stream* the one being recorded, unless the recording was stopped.
    private func adopt(_ stream: SCStream) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !stopping else { return false }
        self.stream = stream
        restarting = false
        return true
    }

    private var isStopping: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopping
    }

    private func beginCapture(with filter: SCContentFilter) async throws {
        pickedFilter = filter

        // Create AVAudioFile for WAV output (interleaved to avoid CoreAudio warning)
        let fileFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: kSystemAudioSampleRate, channels: 1, interleaved: true)!
        let audioFile = try AVAudioFile(forWriting: URL(fileURLWithPath: outputPath),
                                         settings: fileFormat.settings,
                                         commonFormat: .pcmFormatFloat32,
                                         interleaved: true)
        self.audioFile = audioFile

        // Initialize last-loud time before starting capture (no lock needed — callbacks haven't started)
        if silenceTimeout > 0 {
            lastLoudTime = DispatchTime.now().uptimeNanoseconds
        }

        try await openStream(with: filter)

        IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            "ownscribe is recording audio" as CFString,
            &powerAssertionID)

        fputs("Recording system audio to \(outputPath)... Press Ctrl+C to stop.\n", stderr)

        // Start silence timeout timer if configured.
        // Checks every 1s whether both system audio and mic (if active) have been
        // quiet longer than silenceTimeout. Uses the most recent "loud" timestamp
        // from either source so that activity on either channel prevents auto-stop.
        if silenceTimeout > 0 {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 1, repeating: 1.0)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                os_unfair_lock_lock(&self.lastLoudTimeLock)
                var effectiveLastLoud = self.lastLoudTime
                os_unfair_lock_unlock(&self.lastLoudTimeLock)
                // If mic is active, use the more recent of the two
                if let mic = self.micCapture {
                    let micLastLoud = mic.lastLoudTime
                    if micLastLoud > effectiveLastLoud {
                        effectiveLastLoud = micLastLoud
                    }
                }
                guard now >= effectiveLastLoud else { return }
                let elapsed = Double(now - effectiveLastLoud) / 1_000_000_000.0
                if elapsed > self.silenceTimeout {
                    fputs("[SILENCE_TIMEOUT]\n", stderr)
                    self.silenceTimer?.cancel()
                    self.silenceTimer = nil
                    self.onSilenceTimeout?()
                }
            }
            timer.resume()
            silenceTimer = timer
        }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard let audioFile else { return }
        guard CMSampleBufferGetNumSamples(sampleBuffer) > 0 else { return }

        // Capture start host time from first audio buffer
        if startHostTime == 0 {
            startHostTime = mach_absolute_time()
        }

        if fillGap {
            fillGap = false
            // Where the file should be by now; the rest of the call then stays at the right time.
            let missing = Int64(secondsBetween(startHostTime, mach_absolute_time()) * kSystemAudioSampleRate) - totalFrames
            if missing > Int64(kSystemAudioSampleRate / 20) {
                do {
                    try writeSilence(frames: missing, to: audioFile)
                    totalFrames += missing
                } catch {
                    logWriteErrorOnce(error)
                }
            }
        }

        // Get format from sample buffer
        guard let formatDesc = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else { return }
        guard let sampleFormat = AVAudioFormat(streamDescription: asbd) else { return }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard let pcmBuffer = AVAudioPCMBuffer(pcmFormat: sampleFormat, frameCapacity: frameCount) else { return }
        pcmBuffer.frameLength = frameCount

        // Copy audio data into PCM buffer
        let status = CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sampleBuffer, at: 0, frameCount: Int32(frameCount),
            into: pcmBuffer.mutableAudioBufferList
        )
        guard status == noErr else { return }
        LiveFeed.shared?.send(.system, pcmBuffer)

        // Convert non-interleaved → interleaved if needed, then write
        do {
            if sampleFormat.isInterleaved {
                try audioFile.write(from: pcmBuffer)
            } else {
                if audioConverter?.inputFormat != sampleFormat {
                    let interleavedFmt = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                                       sampleRate: sampleFormat.sampleRate,
                                                       channels: sampleFormat.channelCount,
                                                       interleaved: true)!
                    audioConverter = AVAudioConverter(from: sampleFormat, to: interleavedFmt)
                }
                if let converter = audioConverter {
                    let outFmt = converter.outputFormat
                    guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: frameCount) else { return }
                    try converter.convert(to: outBuffer, from: pcmBuffer)
                    try audioFile.write(from: outBuffer)
                }
            }
            loggedWriteError = false
        } catch {
            logWriteErrorOnce(error)
        }

        totalFrames += Int64(frameCount)

        // Peak detection on the pre-conversion buffer — floatChannelData returns nil
        // for interleaved buffers, so we must use the original SCK buffer
        let bufferPeak: Float = pcmBuffer.floatChannelData.map {
            computePeakLevel(in: $0, channels: Int(pcmBuffer.format.channelCount), frames: Int(pcmBuffer.frameLength))
        } ?? 0.0
        if bufferPeak > self.peakLevel { self.peakLevel = bufferPeak }

        // Update last loud time for silence timeout
        if bufferPeak > kSystemLoudThreshold {
            os_unfair_lock_lock(&lastLoudTimeLock)
            lastLoudTime = DispatchTime.now().uptimeNanoseconds
            os_unfair_lock_unlock(&lastLoudTimeLock)
        }

        // Check for silence after ~3 seconds of data
        if !silenceChecked && Double(totalFrames) > kSystemAudioSampleRate * 3 {
            silenceChecked = true
            if peakLevel < 1e-6 {
                silenceWarned = true
                if micCapture != nil {
                    fputs("[SILENCE_WARNING] System audio is silent (mic is still recording). No system audio sources detected.\n", stderr)
                } else {
                    fputs("[SILENCE_WARNING] Audio data received but peak level is near zero (\(peakLevel)). Audio may be silent.\n", stderr)
                    fputs("Check: System Settings > Privacy & Security > Screen Recording — enable your terminal app.\n", stderr)
                }
            }
        }
    }

    /// Once until a write works again: a full disk fails every buffer, many times a second.
    private func logWriteErrorOnce(_ error: Error) {
        guard !loggedWriteError else { return }
        loggedWriteError = true
        fputs("Write error: \(error)\n", stderr)
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        fputs("Stream error: \(error)\n", stderr)
        // Stopped by you, from the menu bar: leave it stopped.
        if (error as? SCStreamError)?.code == .userStopped { return }
        stateLock.lock()
        let again = !stopping && !restarting && self.stream === stream
        if again { restarting = true }
        stateLock.unlock()
        if again { restartStream() }
    }

    /// Starts the stream again, trying for as long as the recording runs: the display may take a
    /// moment to come back, or be off while the Mac's lid is closed.
    private func restartStream(attempt: Int = 0) {
        let delay = attempt == 0 ? 0.5 : min(Double(attempt) * 2, 20)
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.isStopping else { return }
            self.captureQueue.sync { self.fillGap = true }
            Task {
                do {
                    let filter: SCContentFilter
                    if !self.captureModeAll, let picked = self.pickedFilter {
                        filter = picked
                    } else {
                        filter = try await self.allAudioFilter()
                    }
                    try await self.openStream(with: filter)
                    fputs("Recording system audio again.\n", stderr)
                } catch {
                    if attempt == 0 { fputs("System audio didn't come back yet: \(error)\n", stderr) }
                    self.restartStream(attempt: attempt + 1)
                }
            }
        }
    }

    // MARK: - Stop

    func stop() {
        stateLock.lock()
        stopping = true
        let stream = self.stream
        stateLock.unlock()
        silenceTimer?.cancel()
        silenceTimer = nil

        if powerAssertionID != IOPMAssertionID(kIOPMNullAssertionID) {
            IOPMAssertionRelease(powerAssertionID)
            powerAssertionID = IOPMAssertionID(kIOPMNullAssertionID)
        }

        let sem = DispatchSemaphore(value: 0)
        Task.detached { [stream] in
            try? await stream?.stopCapture()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 2)

        // AVAudioFile finalizes on close
        captureQueue.sync { audioFile = nil }

        let seconds = Double(totalFrames) / kSystemAudioSampleRate
        fputs("Saved \(outputPath) (\(String(format: "%.1f", seconds)) seconds, peak=\(String(format: "%.6f", peakLevel)))\n", stderr)
        if totalFrames > 0 && peakLevel < 1e-6 {
            fputs("[SILENCE_WARNING] Recording appears silent. Check Screen Recording permission.\n", stderr)
        }
    }

    enum CaptureError: Error, CustomStringConvertible {
        case cannotOpenFile(String)
        case noDisplay

        var description: String {
            switch self {
            case .cannotOpenFile(let p): return "Cannot open file: \(p)"
            case .noDisplay: return "No display found"
            }
        }
    }
}

// MARK: - List apps

func listAudioApps() {
    print("Running apps:")
    for app in NSWorkspace.shared.runningApplications {
        if app.activationPolicy == .regular, let name = app.localizedName {
            print("  PID \(app.processIdentifier): \(name)")
        }
    }
}

// MARK: - List input devices

func listInputDevices() {
    // Get default input device
    var defaultAddr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)
    var defaultDevice: AudioDeviceID = 0
    var defaultSize = UInt32(MemoryLayout<AudioDeviceID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                &defaultAddr, 0, nil, &defaultSize, &defaultDevice)

    // Enumerate all devices
    var propAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain)

    var dataSize: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject),
                                    &propAddress, 0, nil, &dataSize)
    let deviceCount = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
    var devices = [AudioDeviceID](repeating: 0, count: deviceCount)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),
                                &propAddress, 0, nil, &dataSize, &devices)

    print("Input devices:")
    for deviceID in devices {
        // Get device name
        var nameAddr = AudioObjectPropertyAddress(
            mSelector: kAudioObjectPropertyName,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cfNameRef: Unmanaged<CFString>?
        var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        AudioObjectGetPropertyData(deviceID, &nameAddr, 0, nil, &nameSize, &cfNameRef)
        let name = cfNameRef?.takeRetainedValue() as String? ?? "(unknown)"

        // Check input channel count
        var inputAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var bufSize: UInt32 = 0
        AudioObjectGetPropertyDataSize(deviceID, &inputAddr, 0, nil, &bufSize)
        guard bufSize > 0 else { continue }

        let bufferList = UnsafeMutablePointer<AudioBufferList>.allocate(capacity: 1)
        defer { bufferList.deallocate() }
        AudioObjectGetPropertyData(deviceID, &inputAddr, 0, nil, &bufSize, bufferList)
        let inputChannels = UnsafeMutableAudioBufferListPointer(bufferList)
            .reduce(0) { $0 + Int($1.mNumberChannels) }

        if inputChannels > 0 {
            let suffix = (deviceID == defaultDevice) ? " (default)" : ""
            print("  \(name)\(suffix)")
        }
    }
}

// MARK: - Merge audio files with timestamp alignment

/// Paths of the per-source tracks written next to the merged file with --split-tracks:
/// recording.wav -> recording.them.wav (system audio) and recording.me.wav (microphone).
func splitTrackPaths(for outputPath: String) -> (me: String, them: String) {
    let base = (outputPath as NSString).deletingPathExtension
    return (base + ".me.wav", base + ".them.wav")
}

func mergeAudioFiles(systemPath: String, micPath: String,
                     systemStartHostTime: UInt64, micStartHostTime: UInt64,
                     outputPath: String, splitTracks: Bool = false) throws {
    // A track is empty when it has no frames or never received a buffer (start time 0),
    // e.g. when the microphone permission is denied. Judge by frame count, not file size:
    // AVAudioFile writes a 4 KB header (with a JUNK chunk) even when no audio follows.
    let fm = FileManager.default
    func frameCount(_ path: String) -> Int {
        guard let file = try? AVAudioFile(forReading: URL(fileURLWithPath: path)) else { return 0 }
        return Int(file.length)
    }
    let systemFrames = systemStartHostTime == 0 ? 0 : frameCount(systemPath)
    let micFrames = micStartHostTime == 0 ? 0 : frameCount(micPath)

    // Both empty — clean up temp files and let the caller handle it
    if systemFrames == 0 && micFrames == 0 {
        try? fm.removeItem(atPath: systemPath)
        try? fm.removeItem(atPath: micPath)
        return
    }

    // Mic empty but system has data — just rename system file
    if micFrames == 0 && systemFrames > 0 {
        try? fm.removeItem(atPath: micPath)
        try fm.moveItem(atPath: systemPath, toPath: outputPath)
        if splitTracks {
            // Everything heard came from the other side of the call.
            try? fm.copyItem(atPath: outputPath, toPath: splitTrackPaths(for: outputPath).them)
        }
        fputs("Merged audio saved to \(outputPath) (system only, no mic audio)\n", stderr)
        return
    }

    // Open files — system is optional (may be empty when only mic captured audio)
    let systemFile: AVAudioFile? = systemFrames > 0
        ? try AVAudioFile(forReading: URL(fileURLWithPath: systemPath)) : nil
    let micFile = try AVAudioFile(forReading: URL(fileURLWithPath: micPath))

    let outputSampleRate: Double = kSystemAudioSampleRate
    let outputChannels: AVAudioChannelCount = 1

    // Compute offset in seconds between the two start times using mach_timebase_info
    let offsetFrames: Int64
    if systemFile != nil {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticksToNanos = Double(timebase.numer) / Double(timebase.denom)
        let systemStartNanos = Double(systemStartHostTime) * ticksToNanos
        let micStartNanos = Double(micStartHostTime) * ticksToNanos
        let offsetSeconds = (micStartNanos - systemStartNanos) / 1_000_000_000.0
        // The two streams start within a second or two of each other. A larger gap means a
        // bad timestamp, and padding by it would write hours of silence; align at the start.
        if abs(offsetSeconds) > 30 {
            fputs("Warning: mic and system audio start \(Int(offsetSeconds)) s apart; aligning at the start\n", stderr)
            offsetFrames = 0
        } else {
            offsetFrames = Int64(offsetSeconds * outputSampleRate)
        }
    } else {
        offsetFrames = 0
    }
    let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                      sampleRate: outputSampleRate,
                                      channels: outputChannels,
                                      interleaved: true)!
    let outputFile = try AVAudioFile(forWriting: URL(fileURLWithPath: outputPath),
                                      settings: outputFormat.settings,
                                      commonFormat: .pcmFormatFloat32,
                                      interleaved: true)

    // Optional aligned per-source tracks on the same timeline as the merged file,
    // so segments transcribed from each can be labelled and interleaved by time.
    var meFile: AVAudioFile?
    var themFile: AVAudioFile?
    if splitTracks {
        let paths = splitTrackPaths(for: outputPath)
        meFile = try AVAudioFile(forWriting: URL(fileURLWithPath: paths.me),
                                 settings: outputFormat.settings,
                                 commonFormat: .pcmFormatFloat32,
                                 interleaved: true)
        themFile = try AVAudioFile(forWriting: URL(fileURLWithPath: paths.them),
                                   settings: outputFormat.settings,
                                   commonFormat: .pcmFormatFloat32,
                                   interleaved: true)
    }

    // Mic converter using callback API (handles sample rate + channel conversion)
    let micFormat = micFile.processingFormat
    let micConverter = AVAudioConverter(from: micFormat, to: outputFormat)!
    let micRate = micFormat.sampleRate

    let chunkSize: AVAudioFrameCount = 8192
    let systemLength = systemFile.map { Int64($0.length) } ?? 0
    // Mic file length converted to output-rate frames
    let micLengthOutput = Int64(Double(micFile.length) * outputSampleRate / micRate)

    // Calculate total output length accounting for offset
    let systemEndFrame = (offsetFrames >= 0) ? systemLength : systemLength + (-offsetFrames)
    let micEndFrame = (offsetFrames >= 0) ? micLengthOutput + offsetFrames : micLengthOutput
    let totalOutputFrames = max(systemEndFrame, micEndFrame)

    // Mic region in output timeline
    let micOutputStart: Int64 = (offsetFrames >= 0) ? offsetFrames : 0
    let micOutputEnd: Int64 = micOutputStart + micLengthOutput
    var micDone = false

    var outputFrame: Int64 = 0

    while outputFrame < totalOutputFrames {
        let framesToProcess = AVAudioFrameCount(min(Int64(chunkSize), totalOutputFrames - outputFrame))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: framesToProcess) else { break }
        outBuffer.frameLength = framesToProcess

        // Separate system (them) and mic (me) buffers; the merged output is their sum.
        guard let themBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: framesToProcess),
              let meBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: framesToProcess) else { break }
        themBuffer.frameLength = framesToProcess
        meBuffer.frameLength = framesToProcess
        let outPtr = outBuffer.floatChannelData![0]
        let themPtr = themBuffer.floatChannelData![0]
        let mePtr = meBuffer.floatChannelData![0]
        for i in 0..<Int(framesToProcess * outputChannels) {
            outPtr[i] = 0
            themPtr[i] = 0
            mePtr[i] = 0
        }

        // Read and mix system audio (manual interleave from non-interleaved processingFormat)
        if let systemFile = systemFile {
            let sysFrameInFile = (offsetFrames >= 0) ? outputFrame : outputFrame + offsetFrames
            let writeOffset = max(0, -sysFrameInFile)
            let readStart = max(0, sysFrameInFile)
            if readStart < systemLength && writeOffset < Int64(framesToProcess) {
                let maxRead = Int64(framesToProcess) - writeOffset
                let sysReadCount = AVAudioFrameCount(min(maxRead, systemLength - readStart))
                if sysReadCount > 0 {
                    systemFile.framePosition = AVAudioFramePosition(readStart)
                    if let sysBuf = AVAudioPCMBuffer(pcmFormat: systemFile.processingFormat, frameCapacity: sysReadCount) {
                        try systemFile.read(into: sysBuf, frameCount: sysReadCount)
                        let sysData = sysBuf.floatChannelData!
                        let sysCh = Int(sysBuf.format.channelCount)
                        let wo = Int(writeOffset)
                        for i in 0..<Int(sysBuf.frameLength) {
                            var mix: Float = 0
                            for ch in 0..<sysCh { mix += sysData[ch][i] }
                            themPtr[wo + i] += mix / Float(sysCh)
                        }
                    }
                }
            }
        }

        // Read and mix mic audio using callback-based converter
        let chunkEnd = outputFrame + Int64(framesToProcess)
        if !micDone && chunkEnd > micOutputStart && outputFrame < micOutputEnd {
            let overlapStart = max(outputFrame, micOutputStart)
            let overlapEnd = min(chunkEnd, micOutputEnd)
            let micFramesNeeded = AVAudioFrameCount(overlapEnd - overlapStart)

            if micFramesNeeded > 0 {
                guard let micOutBuf = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: micFramesNeeded) else { break }

                var convError: NSError?
                let status = micConverter.convert(to: micOutBuf, error: &convError) { inNumberOfPackets, outStatus in
                    let remaining = AVAudioFrameCount(micFile.length - micFile.framePosition)
                    if remaining == 0 {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    let toRead = min(inNumberOfPackets, remaining)
                    guard let buf = AVAudioPCMBuffer(pcmFormat: micFormat, frameCapacity: toRead) else {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    do {
                        try micFile.read(into: buf, frameCount: toRead)
                        outStatus.pointee = .haveData
                        return buf
                    } catch {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                }

                if status == .endOfStream {
                    micDone = true
                }

                // Mix converted mic audio into output at correct position
                if micOutBuf.frameLength > 0 {
                    let offsetInChunk = Int(overlapStart - outputFrame)
                    let srcPtr = micOutBuf.floatChannelData![0]
                    let count = Int(micOutBuf.frameLength * outputChannels)
                    for i in 0..<count {
                        mePtr[offsetInChunk * Int(outputChannels) + i] += srcPtr[i]
                    }
                }
            }
        }

        // Mix, then clamp everything to [-1, 1]
        let totalSamples = Int(framesToProcess * outputChannels)
        for i in 0..<totalSamples {
            themPtr[i] = max(-1.0, min(1.0, themPtr[i]))
            mePtr[i] = max(-1.0, min(1.0, mePtr[i]))
            outPtr[i] = max(-1.0, min(1.0, themPtr[i] + mePtr[i]))
        }

        try outputFile.write(from: outBuffer)
        try themFile?.write(from: themBuffer)
        try meFile?.write(from: meBuffer)
        outputFrame += Int64(framesToProcess)
    }

    // Delete temp files
    try? FileManager.default.removeItem(atPath: systemPath)
    try? FileManager.default.removeItem(atPath: micPath)

    let detail = systemFile == nil ? " (mic only, no system audio)" : ""
    fputs("Merged audio saved to \(outputPath)\(detail)\n", stderr)
    if splitTracks {
        fputs("Saved separate tracks for \(outputPath) (me + them)\n", stderr)
    }
}

// MARK: - Main

func printUsage() {
    fputs("""
    ownscribe-audio — system audio capture helper

    USAGE:
        ownscribe-audio capture --output FILE [--mic] [--mic-device NAME] [--silence-timeout N]
                                [--app BUNDLE_ID_PREFIX]... [--split-tracks]
        ownscribe-audio list-apps
        ownscribe-audio list-devices

    OPTIONS:
        --output, -o FILE    Output WAV file path (required for capture)
        --mic                Also capture microphone input
        --mic-device NAME    Use specific mic input device (implies --mic)
        --capture-mode-all   Capture all system audio without showing the source picker
        --silence-timeout N  Auto-stop after N seconds of silence (0 = disabled)
        --app PREFIX         Only capture audio from apps whose bundle ID starts with PREFIX
                             (repeatable; with --capture-mode-all)
        --split-tracks       With --mic, also save aligned FILE.me.wav (mic) and FILE.them.wav (system)
        --help, -h           Show this help

    SUBCOMMANDS:
        capture              Record audio to a WAV file
        list-apps            Show running applications
        list-devices         Show available audio input devices

    """, stderr)
}

func main() {
    let args = CommandLine.arguments
    guard args.count >= 2 else {
        printUsage()
        exit(1)
    }

    let command = args[1]

    switch command {
    case "list-apps":
        listAudioApps()

    case "list-devices":
        listInputDevices()

    case "capture":
        // Initialize NSApplication so the picker GUI can render
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        var outputPath: String?
        var enableMic = false
        var micDeviceName: String?
        var captureModeAll = false
        var silenceTimeout: TimeInterval = 0
        var appBundlePrefixes: [String] = []
        var splitTracks = false

        var i = 2
        while i < args.count {
            switch args[i] {
            case "--output", "-o":
                i += 1
                guard i < args.count else {
                    fputs("Error: --output requires a file path\n", stderr)
                    exit(1)
                }
                outputPath = args[i]
            case "--capture-mode-all":
                captureModeAll = true
            case "--app":
                i += 1
                guard i < args.count else {
                    fputs("Error: --app requires a bundle identifier (prefix)\n", stderr)
                    exit(1)
                }
                appBundlePrefixes.append(args[i])
            case "--split-tracks":
                splitTracks = true
            case "--mic":
                enableMic = true
            case "--mic-device":
                i += 1
                guard i < args.count else {
                    fputs("Error: --mic-device requires a device name\n", stderr)
                    exit(1)
                }
                micDeviceName = args[i]
                enableMic = true  // --mic-device implies --mic
            case "--silence-timeout":
                i += 1
                guard i < args.count, let val = TimeInterval(args[i]) else {
                    fputs("Error: --silence-timeout requires a number of seconds\n", stderr)
                    exit(1)
                }
                if val < 0 {
                    fputs("Error: --silence-timeout must be zero (disabled) or a positive number of seconds\n", stderr)
                    exit(1)
                }
                silenceTimeout = val
            default:
                fputs("Unknown option: \(args[i])\n", stderr)
                printUsage()
                exit(1)
            }
            i += 1
        }

        guard let output = outputPath else {
            fputs("Error: --output is required\n", stderr)
            printUsage()
            exit(1)
        }

        // Determine paths: if mic enabled, use temp files then merge
        let systemPath = enableMic ? output + ".sys.tmp.wav" : output
        let micPath = output + ".mic.tmp.wav"

        let capture = SystemAudioCapture(outputPath: systemPath)
        capture.captureModeAll = captureModeAll
        capture.appBundlePrefixes = appBundlePrefixes
        capture.silenceTimeout = silenceTimeout
        var micCapture: MicCapture?

        if enableMic {
            let mic = MicCapture()
            do {
                try mic.start(outputPath: micPath, deviceName: micDeviceName)
            } catch {
                fputs("Error starting mic capture: \(error)\n", stderr)
                exit(1)
            }
            micCapture = mic
            capture.micCapture = mic
        }

        // Shared shutdown logic for SIGINT, SIGTERM, and silence timeout
        let shutdown: () -> Void = {
            capture.stop()
            if let mic = micCapture {
                mic.stop()
                do {
                    try mergeAudioFiles(
                        systemPath: systemPath,
                        micPath: micPath,
                        systemStartHostTime: capture.startHostTime,
                        micStartHostTime: mic.startHostTime,
                        outputPath: output,
                        splitTracks: splitTracks)
                } catch {
                    fputs("Error merging audio: \(error)\n", stderr)
                }
            }
            exit(0)
        }

        capture.onSilenceTimeout = shutdown

        // Toggle mic mute on SIGUSR1 (sent by Python wrapper)
        var _sigusr1Source: DispatchSourceSignal?  // retained to keep source alive
        if let mic = micCapture {
            signal(SIGUSR1, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
            src.setEventHandler { mic.toggleMute() }
            src.resume()
            _sigusr1Source = src
        }
        _ = _sigusr1Source

        // ownscribe is gone (it crashed or was killed): nobody will stop this recording, so stop,
        // and leave a whole file for `ownscribe recover`. Its end of stderr is closed by then.
        signal(SIGPIPE, SIG_IGN)
        let parent = getppid()
        let parentTimer = DispatchSource.makeTimerSource(queue: .main)
        parentTimer.schedule(deadline: .now() + 2, repeating: 2)
        parentTimer.setEventHandler {
            guard getppid() != parent else { return }
            parentTimer.cancel()  // (also keeps the timer alive until then)
            shutdown()
        }
        parentTimer.resume()

        // Handle Ctrl+C gracefully
        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        signal(SIGINT, SIG_IGN)
        sigintSource.setEventHandler { shutdown() }
        sigintSource.resume()

        let sigtermSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signal(SIGTERM, SIG_IGN)
        sigtermSource.setEventHandler { shutdown() }
        sigtermSource.resume()

        Task {
            do {
                try await capture.start()
            } catch {
                fputs("Error: \(error)\n", stderr)
                exit(1)
            }
        }

        app.run()

    case "--help", "-h":
        printUsage()

    default:
        fputs("Unknown command: \(command)\n", stderr)
        printUsage()
        exit(1)
    }
}

main()
