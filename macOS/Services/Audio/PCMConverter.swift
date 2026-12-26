@preconcurrency import AVFoundation

/// Turns whatever a device delivers into 48 kHz mono 16-bit samples. Use one for each source, from one queue.
final class PCMConverter: @unchecked Sendable {
    static let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: AudioCaptureService.sampleRate,
        channels: 1,
        interleaved: true
    )!

    private var converter: AVAudioConverter?

    /// Returns nil when the format can't be converted.
    func convert(_ buffer: AVAudioPCMBuffer) -> Data? {
        guard buffer.frameLength > 0 else { return Data() }
        // The converter is kept between buffers, because it carries samples over when it changes the rate.
        if converter?.inputFormat != buffer.format {
            converter = AVAudioConverter(from: buffer.format, to: Self.format)
            converter?.downmix = true
        }
        let ratio = Self.format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: Self.format, frameCapacity: capacity) else {
            return nil
        }

        let input = SingleUse(buffer)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            let next = input.take()
            inputStatus.pointee = next == nil ? .noDataNow : .haveData
            return next
        }
        guard status != .error, let samples = output.int16ChannelData?[0] else { return nil }
        return Data(bytes: samples, count: Int(output.frameLength) * MemoryLayout<Int16>.size)
    }

    func convert(_ sampleBuffer: CMSampleBuffer) -> Data? {
        guard let description = sampleBuffer.formatDescription else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        return try? sampleBuffer.withAudioBufferList { list, _ in
            AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer).flatMap { self.convert($0) }
        }
    }

    /// Hands the buffer to the converter once, which asks again until it is told there is no more.
    private final class SingleUse: @unchecked Sendable {
        private var buffer: AVAudioPCMBuffer?
        init(_ buffer: AVAudioPCMBuffer) { self.buffer = buffer }
        func take() -> AVAudioPCMBuffer? {
            defer { buffer = nil }
            return buffer
        }
    }
}
