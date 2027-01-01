import SwiftUI
import AVFoundation
import UIKit
import ImageIO

/// 用户自己导入的 GIF / 视频壁纸
struct MediaWallpaper: UIViewRepresentable {
    let url: URL
    let dim: Double

    func makeUIView(context: Context) -> MediaWallpaperView {
        let v = MediaWallpaperView()
        v.load(url)
        v.setDim(dim)
        return v
    }

    func updateUIView(_ v: MediaWallpaperView, context: Context) {
        v.load(url); v.setDim(dim)
    }
    static func dismantleUIView(_ v:MediaWallpaperView, coordinator:()) { v.stopMedia() }
}

final class MediaWallpaperView: UIView {
    private var player: AVQueuePlayer?
    private var looper: AVPlayerLooper?
    private var playerLayer: AVPlayerLayer?
    private var frames: UIImageView?
    private var current: URL?
    private var decode:Task<Void,Never>?
    override func didMoveToWindow() { super.didMoveToWindow(); if window == nil { pause() } else { resume() } }
    func stopMedia() {
        NotificationCenter.default.removeObserver(self)
        decode?.cancel(); decode=nil; pause(); current=nil
        looper?.disableLooping(); looper=nil; player?.removeAllItems(); player=nil
        playerLayer?.removeFromSuperlayer(); playerLayer=nil
        frames?.animationImages=nil; frames?.removeFromSuperview(); frames=nil
    }
    private let dimView = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        dimView.backgroundColor = .black
        dimView.alpha = 0.3
        addSubview(dimView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer?.frame = bounds
        frames?.frame = bounds
        dimView.frame = bounds
    }

    func setDim(_ d: Double) {
        dimView.alpha = CGFloat(max(0, min(0.92, d)))
    }

    func load(_ url: URL) {
        guard current != url else { return }
        stopMedia(); current=url
        NotificationCenter.default.addObserver(self, selector:#selector(pause),name:UIApplication.willResignActiveNotification,object:nil)
        NotificationCenter.default.addObserver(self, selector:#selector(resume),name:UIApplication.didBecomeActiveNotification,object:nil)
        let ext = url.pathExtension.lowercased()
        if ext == "gif" {
            loadGIF(url)
        } else {
            loadVideo(url)
        }
    }

    // MARK: GIF

    private func loadGIF(_ url: URL) {
        decode = Task { [weak self] in
            let list = await Task.detached(priority:.utility) { () -> [UIImage] in
                guard let src=CGImageSourceCreateWithURL(url as CFURL,nil) else { return [] }
                let n=CGImageSourceGetCount(src), strideBy=max(1,(n+23)/24)
                return stride(from:0,to:n,by:strideBy).compactMap { LumoChatMedia.thumb(src,$0,pixels:480) }
            }.value
            guard !Task.isCancelled,let self,self.current==url,let image=list.first else { return }
            let iv=UIImageView(frame:self.bounds); iv.contentMode = .scaleAspectFill; iv.clipsToBounds=true; iv.image=image
            if list.count>1 { iv.animationImages=list; iv.animationDuration=max(0.6,Double(list.count)/10) }
            self.insertSubview(iv,belowSubview:self.dimView); self.frames=iv; self.resume()
        }
    }

    // MARK: 视频

    private func loadVideo(_ url: URL) {
        let p = AVQueuePlayer()
        p.isMuted = true
        p.actionAtItemEnd = .none

        let item = AVPlayerItem(url: url)
        let l = AVPlayerLayer(player: p)
        l.videoGravity = .resizeAspectFill
        l.frame = bounds
        layer.insertSublayer(l,below:dimView.layer)

        looper = AVPlayerLooper(player: p, templateItem: item)

        player = p
        playerLayer = l

        resume()
    }
    @objc private func pause() { player?.pause(); frames?.stopAnimating() }
    @objc private func resume() {
        guard window != nil, UIApplication.shared.applicationState == .active, !UIAccessibility.isReduceMotionEnabled else { return }
        player?.play(); frames?.startAnimating()
    }
}
