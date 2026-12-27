import AVKit
import AVFoundation
import CoreVideo
import CoreGraphics
import UIKit

@MainActor
final class DesktopPetPiP: NSObject, ObservableObject, AVPictureInPictureControllerDelegate,
                           AVPictureInPictureSampleBufferPlaybackDelegate {
    static let shared = DesktopPetPiP()
    @Published private(set) var supported = AVPictureInPictureController.isPictureInPictureSupported()
    @Published private(set) var active = false
    @Published private(set) var errorText = ""

    let layer = AVSampleBufferDisplayLayer()
    private var controller: AVPictureInPictureController?
    private var timer: Timer?
    private var frameIndex: Int64 = 0
    private var currentImage: CGImage?
    private let size = CGSize(width: 300, height: 360)

    private override init() {
        super.init()
        guard supported else { return }
        layer.videoGravity = .resizeAspect
        layer.controlTimebase = makeTimebase()
        let source = AVPictureInPictureController.ContentSource(sampleBufferDisplayLayer: layer, playbackDelegate: self)
        let candidate: AVPictureInPictureController? = AVPictureInPictureController(contentSource: source)
        if let pip = candidate {
            pip.delegate = self
            pip.canStartPictureInPictureAutomaticallyFromInline = false
            controller = pip
        }
    }

    func start(character: PetCharacter) {
        guard supported, let controller else { errorText = "此设备不支持画中画。"; return }
        guard !VoiceInput.shared.recording else { errorText = "请先结束录音"; return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: .mixWithOthers)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { errorText = error.localizedDescription; return }
        guard let image = UIImage(named: character.imageName)?.cgImage else { errorText = "角色图片未打包。"; return }
        currentImage = image
        errorText = ""
        enqueueFrame()
        if let timebase = layer.controlTimebase { CMTimebaseSetRate(timebase, rate: 1) }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.enqueueFrame() }
        }
        Task { @MainActor in
            for _ in 0..<20 {
                guard timer != nil else { return }
                if controller.isPictureInPicturePossible { controller.startPictureInPicture(); return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            errorText = "系统暂时不能启动画中画，请稍后重试。"; stop()
        }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        controller?.stopPictureInPicture()
    }

    private func makeTimebase() -> CMTimebase? {
        var value: CMTimebase?
        guard CMTimebaseCreateWithSourceClock(allocator: kCFAllocatorDefault, sourceClock: CMClockGetHostTimeClock(), timebaseOut: &value) == noErr,
              let value else { return nil }
        CMTimebaseSetTime(value, time: CMClockGetTime(CMClockGetHostTimeClock()))
        CMTimebaseSetRate(value, rate: 1)
        return value
    }

    private func enqueueFrame() {
        guard let image = currentImage, layer.isReadyForMoreMediaData, let pixel = makePixel(image) else { return }
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
                                                            formatDescriptionOut: &description) == noErr,
              let description else { return }
        let pts = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 1), presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: kCFAllocatorDefault, imageBuffer: pixel,
                                                       formatDescription: description, sampleTiming: &timing,
                                                       sampleBufferOut: &sample) == noErr, let sample else { return }
        layer.enqueue(sample)
    }

    private func makePixel(_ image: CGImage) -> CVPixelBuffer? {
        let w = Int(size.width), h = Int(size.height)
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true,
                                      kCVPixelBufferCGBitmapContextCompatibilityKey: true,
                                      kCVPixelBufferIOSurfacePropertiesKey: [:]]
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, w, h, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &output) == kCVReturnSuccess,
              let output else { return nil }
        CVPixelBufferLockBaseAddress(output, [])
        defer { CVPixelBufferUnlockBaseAddress(output, []) }
        guard let base = CVPixelBufferGetBaseAddress(output),
              let context = CGContext(data: base, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(output), space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: w, height: h))
        let scale = min(CGFloat(w) / CGFloat(image.width), CGFloat(h) / CGFloat(image.height))
        let draw = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        context.draw(image, in: CGRect(x: (CGFloat(w)-draw.width)/2, y: (CGFloat(h)-draw.height)/2, width: draw.width, height: draw.height))
        return output
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController, setPlaying playing: Bool) {
        if let timebase = layer.controlTimebase { CMTimebaseSetRate(timebase, rate: playing ? 1 : 0) }
        if playing { enqueueFrame() }
    }
    func pictureInPictureControllerTimeRangeForPlayback(_ controller: AVPictureInPictureController) -> CMTimeRange {
        CMTimeRange(start: .zero, duration: CMTime(value: Int64.max/2, timescale: 1))
    }
    func pictureInPictureControllerIsPlaybackPaused(_ controller: AVPictureInPictureController) -> Bool { false }
    func pictureInPictureController(_ controller: AVPictureInPictureController, didTransitionToRenderSize size: CMVideoDimensions) { enqueueFrame() }
    func pictureInPictureController(_ controller: AVPictureInPictureController, skipByInterval interval: CMTime, completion: @escaping () -> Void) { completion() }
    func pictureInPictureControllerShouldProhibitBackgroundAudioPlayback(_ controller: AVPictureInPictureController) -> Bool { false }
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) { active = true }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) { active = false; timer?.invalidate(); timer = nil }
    func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) { errorText = error.localizedDescription; active = false; timer?.invalidate(); timer = nil }
}
