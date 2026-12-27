import AudioToolbox
import CoreAudio
import Foundation
import os

/// What the Mac is playing, as five bar heights, through a Core Audio process tap of all output (macOS 14.2+,
/// asks once for "Registrazione audio di sistema"). Audio is analysed in memory and dropped: nothing is stored or sent.
/// Runs only while a visualizer is on screen and music plays.
final class AudioSpectrum {
    static let shared = AudioSpectrum()
    private var users = 0
    private var engine: (levels: () -> [Float]?, stop: @Sendable () -> Void)?
    private var starting = false
    private var stopLater: DispatchWorkItem?
    /// Creating and destroying a tap blocks for tens of ms: never on the main thread.
    private let queue = DispatchQueue(label: "nothc7y.spectrum.setup", qos: .userInitiated)

    enum Signal { case unavailable, silent, live([Float]) }

    /// unavailable: no tap (older macOS, Core Audio refused), the bars use a canned animation.
    /// silent: the tap runs but hears nothing while the player says it is playing, i.e. the music plays on
    /// another device (Spotify Connect, AirPlay from the phone...).
    var signal: Signal {
        guard let engine else { return starting ? .live([0, 0, 0, 0, 0]) : .unavailable }
        return engine.levels().map(Signal.live) ?? .silent
    }

    func retain() {
        users += 1
        guard users == 1, #available(macOS 14.2, *) else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "NCNoTap") { return } // screenshots without the permission prompt
        #endif
        stopLater?.cancel()
        stopLater = nil
        guard engine == nil, !starting else { return }
        starting = true
        queue.async {
            let tap = TapEngine()
            let ok = tap.start()
            DispatchQueue.main.async {
                self.starting = false
                if ok { self.engine = (tap.levels, tap.stop) }
                if self.users == 0 { self.scheduleStop() }
            }
        }
    }

    func release() {
        users = max(0, users - 1)
        if users == 0 { scheduleStop() }
    }

    /// A few seconds of grace: opening and closing the panel swaps the bars, the tap can stay up meanwhile.
    private func scheduleStop() {
        stopLater?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.users == 0, let stop = self.engine?.stop else { return }
            self.engine = nil
            self.queue.async { stop() }
        }
        stopLater = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: work)
    }
}

@available(macOS 14.2, *)
nonisolated private final class TapEngine: @unchecked Sendable {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "nothc7y.spectrum", qos: .userInteractive)
    // Touched only on `queue`.
    private var analyzer = SpectrumAnalyzer()
    private var buffer = [Float](repeating: 0, count: SpectrumAnalyzer.size)
    private var filled = 0
    private var sampleRate = 48_000.0
    // lastSignal starts now: a 2 s grace before an empty tap counts as "playing elsewhere".
    private let shared = OSAllocatedUnfairLock(initialState: (levels: [Float](repeating: 0, count: 5), lastSignal: Date()))

    func levels() -> [Float]? {
        let s = shared.withLock { $0 }
        return Date().timeIntervalSince(s.lastSignal) < 2 ? s.levels : nil
    }

    func start() -> Bool {
        let desc = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        guard AudioHardwareCreateProcessTap(desc, &tap) == noErr else { return false }
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format) == noErr,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0, format.mBitsPerChannel == 32 else { stop(); return false }
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 48_000
        // Tap only, no real sub-device: adding the output device would pull in AirPods' microphone (and its
        // low-quality call mode).
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "nothc7y visualizer",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &aggregate) == noErr,
              AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue, { _, input, _, _, _ in self.consume(input) }) == noErr,
              AudioDeviceStart(aggregate, proc) == noErr else { stop(); return false }
        return true
    }

    func stop() {
        if let proc {
            AudioDeviceStop(aggregate, proc)
            AudioDeviceDestroyIOProcID(aggregate, proc)
            self.proc = nil
        }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = kAudioObjectUnknown }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap); tap = kAudioObjectUnknown }
    }

    /// Mixes to mono (interleaved or one buffer per channel) and analyses every full window.
    private func consume(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, first.mData != nil else { return }
        let channels = max(1, Int(first.mNumberChannels))
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        let buffers = list.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
        var signal = false
        for f in 0..<frames {
            var sum: Float = 0
            if buffers.count > 1 {
                for b in buffers { sum += b[f] }
                sum /= Float(buffers.count)
            } else {
                for c in 0..<channels { sum += buffers[0][f * channels + c] }
                sum /= Float(channels)
            }
            if sum != 0 { signal = true }
            buffer[filled] = sum
            filled += 1
            if filled == buffer.count {
                analyzer.process(buffer, sampleRate: sampleRate)
                filled = 0
                let levels = analyzer.levels
                shared.withLock { $0.levels = levels }
            }
        }
        // Remote playback (and a denied permission) delivers exact zeros: no timestamp, so `levels` goes nil after 2 s.
        if signal { shared.withLock { $0.lastSignal = Date() } }
    }
}
