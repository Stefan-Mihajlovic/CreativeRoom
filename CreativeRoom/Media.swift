import AppKit
import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct EmbeddedMovie: Codable, Equatable {
    var id = UUID()
    let data: Data
    let ext: String
    let duration: Double
}

enum MediaImport {
    static let movieLimit = 128 * 1024 * 1024
    static func type(_ url: URL) -> UTType? {
        guard url.isFileURL, let t = UTType(filenameExtension:url.pathExtension),
              t.conforms(to:.movie) || t.conforms(to:.image) else { return nil }
        return t
    }
    static func fileURLs(on board: NSPasteboard) -> [URL] {
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }

    static func imageLayer(_ url: URL) throws -> Layer {
        guard type(url)?.conforms(to: .image) == true else { throw CocoaError(.fileReadUnknown) }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        guard let image = NSImage(data: data), image.isValid, image.size.width > 0, image.size.height > 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Layer(kind: .image, name: url.deletingPathExtension().lastPathComponent, x: 0, y: 0,
                     width: image.size.width, height: image.size.height, paint: LayerPaint(image: data))
    }

    static func layer(_ url: URL) async throws -> Layer {
        guard let type = type(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
        let name = url.deletingPathExtension().lastPathComponent
        if type.conforms(to:.movie) {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= movieLimit else {
                throw NSError(domain:"CreativeRoom",code:1,userInfo:[NSLocalizedDescriptionKey:"Choose a video smaller than 128 MB to embed in this design."])
            }
            let asset = AVURLAsset(url:url)
            guard let track = try await asset.loadTracks(withMediaType:.video).first,
                  try await asset.load(.isPlayable) else { throw CocoaError(.fileReadCorruptFile) }
            let native = try await track.load(.naturalSize), transform = try await track.load(.preferredTransform)
            let rect = CGRect(origin:.zero,size:native).applying(transform)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0, rect.width > 0, rect.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
            let gen = AVAssetImageGenerator(asset:asset)
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width:1600,height:1600)
            let cg = try await gen.image(at:.zero).image
            let poster = NSBitmapImageRep(cgImage:cg).representation(using:.jpeg, properties:[.compressionFactor:0.9])
            var layer = Layer(kind:.video,name:name,x:0,y:0,width:rect.width,height:rect.height,imageData:poster)
            layer.movie = EmbeddedMovie(data:try Data(contentsOf:url),ext:url.pathExtension.lowercased(),duration:duration)
            return layer
        }
        return try imageLayer(url)
    }
}

private final class PlaybackFile {
    let url: URL
    init(_ movie: EmbeddedMovie) throws {
        let ext = ["mp4","mov","m4v","mpg","mpeg","avi","webm"].contains(movie.ext) ? movie.ext : "mov"
        url = FileManager.default.temporaryDirectory.appendingPathComponent("CreativeRoom-\(UUID().uuidString).\(ext)")
        try movie.data.write(to:url,options:.atomic)
    }
    deinit { try? FileManager.default.removeItem(at:url) }
}

/// Frames pass through the same scene compositor as images, preserving masks, paint order and effects.
final class MoviePlayback {
    private final class Stream {
        let id: UUID
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes:[kCVPixelBufferPixelFormatTypeKey as String:kCVPixelFormatType_32BGRA])
        var player: AVPlayer?, file: PlaybackFile?, load: Task<Void,Never>?, image: NSImage?
        var wantsPlay = true, loop = true, muted = true
        init(_ movie: EmbeddedMovie) {
            id = movie.id
            load = Task { @MainActor [weak self] in
                do {
                    let file = try await Task.detached(priority:.userInitiated) { try PlaybackFile(movie) }.value
                    let asset = AVURLAsset(url:file.url)
                    // The output must include the display transform (e.g. portrait footage from a phone).
                    let composition = try? await AVVideoComposition.videoComposition(withPropertiesOf:asset)
                    guard let self, !Task.isCancelled else { return }
                    let item = AVPlayerItem(asset:asset)
                    item.videoComposition = composition
                    item.add(self.output)
                    self.file = file
                    self.player = AVPlayer(playerItem:item)
                    self.player?.isMuted = self.muted
                } catch { /* Keep the portable poster visible for an unavailable codec. */ }
            }
        }
        deinit { load?.cancel(); player?.pause() }
    }
    private var streams = [UUID:Stream]()
    private var seen = Set<UUID>()
    private var available: Set<UUID>?
    private var timer: Timer?
    weak var view: NSView?
    var enabled = true
    private static let ci = StudioImageRenderer.context
    func begin(_ v: NSView, on graph: PageScene? = nil) {
        view = v; seen.removeAll(keepingCapacity:true)
        if let graph, !streams.isEmpty {
            let visible = graph.ordered.filter { $0.visible && $0.layer.movie != nil }.map(\.layer)
            available = Set(visible.map(\.id))
            for layer in visible {
                if let s = streams[layer.id] { configure(s,layer) }
            }
        } else { available = nil }
    }
    private func configure(_ stream: Stream,_ layer: Layer) {
        if !stream.wantsPlay && layer.videoPlaying == true, let player = stream.player,
           let end = player.currentItem?.duration.seconds, player.currentTime().seconds >= end-0.01 {
            player.seek(to:.zero)
        }
        stream.wantsPlay = layer.videoPlaying == true
        stream.muted = layer.videoMuted != false
        stream.loop = layer.videoLoop != false
        if !stream.wantsPlay { stream.player?.pause() }
    }
    func frame(_ layer: Layer) -> NSImage? {
        guard let movie = layer.movie else { return nil }
        seen.insert(layer.id)
        if streams[layer.id]?.id != movie.id { streams[layer.id] = nil }
        if streams[layer.id] == nil && layer.videoPlaying == true { streams[layer.id] = Stream(movie) }
        guard let stream = streams[layer.id] else { return nil }
        configure(stream,layer)
        if let player = stream.player {
            player.isMuted = stream.muted
            let time = player.currentTime()
            if stream.output.hasNewPixelBuffer(forItemTime:time),
               let buffer = stream.output.copyPixelBuffer(forItemTime:time,itemTimeForDisplay:nil) {
                let ci = CIImage(cvPixelBuffer:buffer)
                if let cg = Self.ci.createCGImage(ci,from:ci.extent) { stream.image = NSImage(cgImage:cg,size:.zero) }
            }
        }
        return stream.image
    }
    func end() {
        streams = streams.filter { (available ?? seen).contains($0.key) }
        if streams.values.contains(where: { $0.wantsPlay }) {
            if timer == nil {
                let t = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in self?.tick() }
                RunLoop.main.add(t, forMode:.common); timer = t
            }
        } else { timer?.invalidate(); timer = nil }
    }
    private func tick() {
        let visible = enabled && view?.window?.isVisible == true && view?.window?.occlusionState.contains(.visible) == true && view?.isHiddenOrHasHiddenAncestor == false
        for stream in streams.values {
            guard let player = stream.player else { continue }
            guard visible && stream.wantsPlay else { if player.rate != 0 { player.pause() }; continue }
            if player.rate == 0 && player.currentItem?.status == .readyToPlay {
                if let d = player.currentItem?.duration.seconds, player.currentTime().seconds >= d-0.01 {
                    if stream.loop { player.seek(to:.zero); player.play() }
                } else { player.play() }
            }
        }
        if visible { view?.needsDisplay = true }
    }
    deinit { timer?.invalidate() }
}
