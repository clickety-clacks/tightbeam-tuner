import CoreImage
import CoreVideo
import Metal
import RealityKit
import UIKit

/// One window another person shares, shown where they have it: a flat, read-only picture of its
/// decoded video, the sharer's size, posed in the shared Immersive Space's own coordinates. It takes
/// no input. Frames arrive on the transport's thread; the newest waits for the main actor, which
/// draws it into the entity's texture, and any that arrive meanwhile replace it.
@MainActor
final class SharedWindowViewer {
    let entity = Entity()
    let id: UUID
    private let screen: SharedWindowScreen
    private let plane = ModelEntity()
    private var texture: LowLevelTexture?
    private var textureSize: (width: Int, height: Int) = (0, 0)
    private var shownSize: SIMD2<Float> = .zero
    private(set) var presentedFrames = 0
    private(set) var lastFrameSize: (width: Int, height: Int) = (0, 0)
    private static let device = MTLCreateSystemDefaultDevice()
    private static let commandQueue = device?.makeCommandQueue()
    private static let imageContext = device.map {
        CIContext(mtlDevice: $0, options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])
    }

    init(remote: any RemoteSharedWindow) {
        id = remote.id
        entity.name = "shared-window-\(remote.id.uuidString)"
        plane.name = "shared-window-picture"
        entity.addChild(plane)
        let screen = SharedWindowScreen()
        self.screen = screen
        screen.viewer = self
        apply(remote.placement)
        remote.setRenderer(screen)
    }

    /// Stops taking frames: none that is still on its way is shown.
    func detach(from remote: any RemoteSharedWindow) {
        remote.setRenderer(nil)
        screen.viewer = nil
        entity.removeFromParent()
    }

    func apply(_ placement: SharedWindowPlacement) {
        entity.transform = Transform(scale: .one, rotation: placement.orientation, translation: placement.position)
        guard placement.size != shownSize, placement.size.x > 0, placement.size.y > 0 else { return }
        shownSize = placement.size
        let material = plane.model?.materials.first ?? UnlitMaterial(color: .black)
        plane.model = ModelComponent(mesh: .generatePlane(width: placement.size.x, height: placement.size.y), materials: [material])
    }

    /// Draws the newest frame into the texture the picture shows.
    fileprivate func present(_ buffer: CVPixelBuffer) {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0, let queue = Self.commandQueue, let context = Self.imageContext else { return }
        if texture == nil || textureSize != (width, height) {
            // The frame's bytes are sRGB, so the texture says so and is read as such; they are
            // written as they are through a plain view of it. Unlit and not tone mapped, the
            // picture shows the window's own colors.
            let descriptor = LowLevelTexture.Descriptor(
                pixelFormat: .bgra8Unorm_srgb, width: width, height: height, depth: 1, mipmapLevelCount: 1,
                textureUsage: [.shaderRead, .shaderWrite, .renderTarget, .pixelFormatView]
            )
            guard let made = try? LowLevelTexture(descriptor: descriptor),
                  let resource = try? TextureResource(from: made) else { return }
            texture = made
            textureSize = (width, height)
            var material = UnlitMaterial(applyPostProcessToneMap: false)
            material.color = .init(tint: .white, texture: .init(resource))
            if let model = plane.model {
                plane.model = ModelComponent(mesh: model.mesh, materials: [material])
            } else {
                plane.model = ModelComponent(mesh: .generatePlane(width: shownSize.x, height: shownSize.y), materials: [material])
            }
        }
        guard let texture, let commands = queue.makeCommandBuffer() else { return }
        let written = texture.replace(using: commands)
        let target = written.makeTextureView(pixelFormat: .bgra8Unorm) ?? written
        // Core Image counts rows from the bottom; the texture's go from the top.
        let image = CIImage(cvPixelBuffer: buffer)
            .transformed(by: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -CGFloat(height)))
        context.render(image, to: target, commandBuffer: commands, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        commands.commit()
        presentedFrames += 1
        lastFrameSize = (width, height)
    }

    #if DEBUG
    /// What the picture's texture holds now, read back from it.
    func shownSignature() -> SharedWindowSignature? {
        guard let texture, let device = Self.device, let queue = Self.commandQueue,
              let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() else { return nil }
        let source = texture.read()
        let bytesPerRow = source.width * 4
        guard let staging = device.makeBuffer(length: bytesPerRow * source.height, options: .storageModeShared) else { return nil }
        blit.copy(from: source, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: source.width, height: source.height, depth: 1),
                  to: staging, destinationOffset: 0, destinationBytesPerRow: bytesPerRow,
                  destinationBytesPerImage: bytesPerRow * source.height)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return SharedWindowSignature.of(base: staging.contents(), width: source.width, height: source.height,
                                        bytesPerRow: bytesPerRow, isBGRA: true)
    }

    /// The picture's place relative to the root the viewers are under, and the size it is drawn.
    var shownPlacement: [Float] {
        let matrix = entity.transform
        let bounds = plane.model?.mesh.bounds.extents ?? .zero
        return [matrix.translation.x, matrix.translation.y, matrix.translation.z,
                matrix.rotation.vector.x, matrix.rotation.vector.y, matrix.rotation.vector.z, matrix.rotation.vector.w,
                bounds.x, bounds.y]
    }

    /// The material the picture is drawn with shows the texture frames go into.
    var showsTexture: Bool {
        guard let material = plane.model?.materials.first as? UnlitMaterial else { return false }
        return material.color.texture != nil && texture != nil
    }
    #endif
}

/// Takes decoded frames on the transport's thread and gives the newest to the viewer on the main actor.
private final class SharedWindowScreen: SharedWindowFrameRenderer, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: CVPixelBuffer?
    private var isScheduled = false
    @MainActor weak var viewer: SharedWindowViewer?

    /// Frames come unrotated from this app's capture, so `rotation` is always zero here.
    func render(_ pixelBuffer: CVPixelBuffer, rotation: Int) {
        lock.lock()
        pending = pixelBuffer
        let schedule = !isScheduled
        isScheduled = true
        lock.unlock()
        guard schedule else { return }
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                lock.lock()
                let buffer = pending
                pending = nil
                isScheduled = false
                lock.unlock()
                // A viewer that has gone shows nothing more.
                if let buffer, let viewer { viewer.present(buffer) }
            }
        }
    }
}
