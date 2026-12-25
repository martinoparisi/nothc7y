import Accelerate

/// Turns mono audio into five bar heights (bass → treble), 0...1.
/// All bands share one slowly falling peak, so the bars keep their real proportions (a bass line moves the left bar,
/// a hi-hat the right one) and quiet or loud songs both fill the range without pinning it at the top.
nonisolated struct SpectrumAnalyzer {
    static let size = 1024
    /// Band edges in Hz: 30-120 bass, 120-400 low mids, 400-1.5k mids, 1.5-5k presence, 5-14k treble.
    static let edges: [Double] = [30, 120, 400, 1500, 5000, 14_000]
    private let dft = try? vDSP.DiscreteFourierTransform(previous: nil, count: size, direction: .forward,
                                                         transformType: .complexComplex, ofType: Float.self)
    private let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: size, isHalfWindow: false)
    private let zeros = [Float](repeating: 0, count: size)
    /// Music carries less energy up high: a fixed lift so the treble bars are not always flat.
    private static let tilt: [Float] = [0, 2, 4, 8, 12]
    private var peak: Float = -50
    private(set) var levels = [Float](repeating: 0, count: 5)

    /// `samples` must hold `size` values.
    mutating func process(_ samples: [Float], sampleRate: Double) {
        guard let dft, samples.count == Self.size else { return }
        var re = [Float](repeating: 0, count: Self.size), im = re
        dft.transform(inputReal: vDSP.multiply(samples, window), inputImaginary: zeros, outputReal: &re, outputImaginary: &im)
        // |X|² scaled so a full-scale sine reads about 0 dB (Hann window: peak bin ≈ N/4).
        let power = vDSP.divide(vDSP.add(vDSP.square(re), vDSP.square(im)), Float(Self.size * Self.size) / 16)
        let hzPerBin = sampleRate / Double(Self.size)
        let db = (0..<5).map { b -> Float in
            let lo = max(1, Int(Self.edges[b] / hzPerBin)), hi = min(Self.size / 2, max(lo + 1, Int(Self.edges[b + 1] / hzPerBin)))
            return 10 * log10(vDSP.sum(power[lo..<hi]) + 1e-12) + Self.tilt[b]
        }
        // ~3.5 dB/s fall at ~47 analyses/s; never below -50 dB so near-silence is not blown up.
        peak = max(db.max() ?? -50, peak - 0.075, -50)
        for b in 0..<5 {
            // 3 dB of headroom over the running peak: the loudest band sits around 80 %, only real hits fill the bar.
            let x = max(0, min(1, (db[b] - (peak - 33)) / 36))
            let target = x * x // most frames sit low-mid, only real hits reach the top
            levels[b] += (target - levels[b]) * (target > levels[b] ? 0.6 : 0.18)
        }
    }
}
