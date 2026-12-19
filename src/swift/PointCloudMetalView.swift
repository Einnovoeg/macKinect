import AppKit
import SwiftUI
import MetalKit
import simd

struct PointCloudMetalView: NSViewRepresentable {
    let cloud: PointCloud
    let mesh: ScanMesh?
    let content: ScanRenderContent
    let colorStyle: ScanColorStyle
    let showGrid: Bool
    let cropBox: ScanCropBox?
    let dataRevision: Int
    let meshRevision: Int
    let resetViewToken: Int

    func makeNSView(context: Context) -> PointCloudMetalViewNSView {
        let view = PointCloudMetalViewNSView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        return view
    }

    func updateNSView(_ view: PointCloudMetalViewNSView, context: Context) {
        view.update(
            cloud: cloud,
            mesh: mesh,
            content: content,
            colorStyle: colorStyle,
            showGrid: showGrid,
            cropBox: cropBox,
            dataRevision: dataRevision,
            meshRevision: meshRevision,
            resetViewToken: resetViewToken
        )
    }
}

private struct MetalPointVertex {
    var position: SIMD3<Float>
    var normal: SIMD3<Float>
    var color: SIMD4<Float>
}

final class PointCloudMetalViewNSView: MTKView, MTKViewDelegate {
    private var commandQueue: MTLCommandQueue?
    private var pipelineState: MTLRenderPipelineState?
    private var depthState: MTLDepthStencilState?

    private var geometryBuffer: MTLBuffer?
    private var indexBuffer: MTLBuffer?
    private var lineBuffer: MTLBuffer?
    private var geometryVertexCount = 0
    private var geometryIndexCount = 0
    private var lineVertexCount = 0
    private var isMeshGeometry = false
    private var lastDataRevision = -1
    private var lastMeshRevision = -1
    private var lastResetToken = -1
    private var lastCloudWasEmpty = true
    private var lastBounds: ScanBounds?
    private var lastColorStyle: ScanColorStyle?
    private var lastShowGrid: Bool?
    private var lastCropBox: ScanCropBox?

    // Orbit camera.
    private var target = SIMD3<Float>(0, 0, 0.6)
    private var yaw: Float = 0
    private var pitch: Float = 0.3
    private var distance: Float = 1.6
    private var sceneRadius: Float = 0.4
    private var lastMouseLocation = NSPoint.zero

    override init(frame frameRect: CGRect, device: MTLDevice?) {
        super.init(frame: frameRect, device: device)
        colorPixelFormat = .bgra8Unorm
        depthStencilPixelFormat = .depth32Float
        clearDepth = 1.0
        clearColor = MTLClearColor(red: 0.052, green: 0.066, blue: 0.082, alpha: 1.0)
        isPaused = true
        enableSetNeedsDisplay = true
        framebufferOnly = true
        delegate = self
        setupMetal()
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var acceptsFirstResponder: Bool { true }

    private func setupMetal() {
        guard let device, let queue = device.makeCommandQueue() else { return }
        commandQueue = queue
        let shaderSource = """
        #include <metal_stdlib>
        using namespace metal;

        struct VertexIn {
            float3 position;
            float3 normal;
            float4 color;
        };

        struct VertexOut {
            float4 position [[position]];
            float3 normal;
            float4 color;
            float pointSize [[point_size]];
        };

        vertex VertexOut kinectVertex(
            const device VertexIn* vertices [[buffer(0)]],
            constant float4x4& mvp [[buffer(1)]],
            constant float& pointSize [[buffer(2)]],
            uint vid [[vertex_id]]
        ) {
            VertexOut out;
            float4 world = float4(vertices[vid].position, 1.0);
            out.position = mvp * world;
            out.normal = vertices[vid].normal;
            out.color = vertices[vid].color;
            out.pointSize = pointSize;
            return out;
        }

        fragment float4 kinectFragment(
            VertexOut in [[stage_in]],
            constant float& lit [[buffer(0)]]
        ) {
            float shade = 1.0;
            if (lit > 0.5) {
                float3 n = normalize(in.normal + float3(0.0, 0.0001, 0.0));
                float3 lightDirection = normalize(float3(0.35, -0.75, 0.55));
                float diffuse = max(dot(n, lightDirection), 0.0);
                shade = 0.34 + 0.66 * diffuse;
            }
            return float4(in.color.rgb * shade, in.color.a);
        }
        """
        do {
            let library = try device.makeLibrary(source: shaderSource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: "kinectVertex")
            descriptor.fragmentFunction = library.makeFunction(name: "kinectFragment")
            descriptor.colorAttachments[0].pixelFormat = colorPixelFormat
            descriptor.depthAttachmentPixelFormat = depthStencilPixelFormat
            pipelineState = try device.makeRenderPipelineState(descriptor: descriptor)

            let depthDescriptor = MTLDepthStencilDescriptor()
            depthDescriptor.depthCompareFunction = .lessEqual
            depthDescriptor.isDepthWriteEnabled = true
            depthState = device.makeDepthStencilState(descriptor: depthDescriptor)
        } catch {
            pipelineState = nil
        }
    }

    func update(
        cloud: PointCloud,
        mesh: ScanMesh?,
        content: ScanRenderContent,
        colorStyle: ScanColorStyle,
        showGrid: Bool,
        cropBox: ScanCropBox?,
        dataRevision: Int,
        meshRevision: Int,
        resetViewToken: Int
    ) {
        let useMesh = content == .mesh && mesh?.isEmpty == false
        let needsGeometry = dataRevision != lastDataRevision ||
            meshRevision != lastMeshRevision ||
            useMesh != isMeshGeometry
        let styleChanged = lastColorStyle != colorStyle
        let linesChanged = lastShowGrid != showGrid || lastCropBox != cropBox
        let becameNonEmpty = lastCloudWasEmpty && !cloud.isEmpty
        if needsGeometry || styleChanged {
            rebuildGeometry(cloud: cloud, mesh: mesh, useMesh: useMesh, colorStyle: colorStyle, showGrid: showGrid, cropBox: cropBox)
            lastDataRevision = dataRevision
            lastMeshRevision = meshRevision
            isMeshGeometry = useMesh
            lastColorStyle = colorStyle
            lastShowGrid = showGrid
            lastCropBox = cropBox
        } else if linesChanged {
            rebuildLines(cloud: cloud, mesh: mesh, showGrid: showGrid, cropBox: cropBox)
            lastShowGrid = showGrid
            lastCropBox = cropBox
        }
        lastCloudWasEmpty = cloud.isEmpty

        let bounds = useMesh ? mesh?.bounds : cloud.bounds
        if resetViewToken != lastResetToken || (becameNonEmpty && bounds != nil) {
            fitCamera(to: bounds)
            lastResetToken = resetViewToken
        } else if let bounds, let previous = lastBounds, bounds.radius > 0, previous.radius > 0,
                  abs(bounds.radius - previous.radius) > previous.radius * 0.8 {
            sceneRadius = max(bounds.radius, 0.02)
        }
        lastBounds = bounds
        needsDisplay = true
    }

    private func fitCamera(to bounds: ScanBounds?) {
        guard let bounds else {
            target = SIMD3<Float>(0, 0, 0.7)
            sceneRadius = 0.4
            distance = 1.6
            yaw = 0
            pitch = 0.3
            return
        }
        target = bounds.center
        sceneRadius = max(bounds.radius, 0.02)
        let fov: Float = 42.0 * .pi / 180.0
        distance = max(sceneRadius / sin(fov * 0.5) * 0.98, 0.18)
        yaw = 0
        pitch = 0.28
    }

    private func rebuildGeometry(
        cloud: PointCloud,
        mesh: ScanMesh?,
        useMesh: Bool,
        colorStyle: ScanColorStyle,
        showGrid: Bool,
        cropBox: ScanCropBox?
    ) {
        geometryBuffer = nil
        indexBuffer = nil
        geometryVertexCount = 0
        geometryIndexCount = 0
        guard let device else { return }

        var depthRange: (min: Float, max: Float) = (0, 1)
        if let bounds = useMesh ? mesh?.bounds : cloud.bounds {
            depthRange = (bounds.min.z, max(bounds.max.z, bounds.min.z + 0.001))
        }

        func renderColor(r: UInt8, g: UInt8, b: UInt8, position: SIMD3<Float>) -> SIMD4<Float> {
            switch colorStyle {
            case .color:
                return SIMD4<Float>(Float(r) / 255, Float(g) / 255, Float(b) / 255, 1)
            case .clay:
                return SIMD4<Float>(0.76, 0.78, 0.80, 1)
            case .depth:
                let t = min(max((position.z - depthRange.min) / (depthRange.max - depthRange.min), 0), 1)
                let low = SIMD3<Float>(0.10, 0.52, 0.72)
                let high = SIMD3<Float>(0.98, 0.72, 0.36)
                let mixed = low + (high - low) * t
                return SIMD4<Float>(mixed.x, mixed.y, mixed.z, 1)
            }
        }

        if useMesh, let mesh, !mesh.isEmpty {
            var vertices: [MetalPointVertex] = []
            vertices.reserveCapacity(mesh.vertices.count)
            for v in mesh.vertices {
                vertices.append(MetalPointVertex(
                    position: v.position,
                    normal: v.normal,
                    color: renderColor(r: v.r, g: v.g, b: v.b, position: v.position)
                ))
            }
            if let buffer = device.makeBuffer(
                bytes: vertices,
                length: vertices.count * MemoryLayout<MetalPointVertex>.stride,
                options: .storageModeShared
            ) {
                geometryBuffer = buffer
                geometryVertexCount = vertices.count
            }
            if let buffer = mesh.indices.withUnsafeBytes({ raw in
                device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
            }) {
                indexBuffer = buffer
                geometryIndexCount = mesh.indices.count
            }
        } else if !cloud.isEmpty {
            var vertices: [MetalPointVertex] = []
            vertices.reserveCapacity(cloud.count)
            for p in cloud.points {
                let position = SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z))
                vertices.append(MetalPointVertex(
                    position: position,
                    normal: SIMD3<Float>(0, -1, 0),
                    color: renderColor(r: p.r, g: p.g, b: p.b, position: position)
                ))
            }
            if let buffer = device.makeBuffer(
                bytes: vertices,
                length: vertices.count * MemoryLayout<MetalPointVertex>.stride,
                options: .storageModeShared
            ) {
                geometryBuffer = buffer
                geometryVertexCount = vertices.count
            }
        }
        rebuildLines(cloud: cloud, mesh: mesh, showGrid: showGrid, cropBox: cropBox)
    }

    private func rebuildLines(cloud: PointCloud, mesh: ScanMesh?, showGrid: Bool, cropBox: ScanCropBox?) {
        lineBuffer = nil
        lineVertexCount = 0
        guard let device else { return }
        let resolvedBounds = cloud.bounds ?? mesh?.bounds
        guard let bounds = resolvedBounds ?? (showGrid ? ScanBounds(min: SIMD3<Float>(-0.3, -0.3, 0.45), max: SIMD3<Float>(0.3, 0.3, 0.95)) : nil) else { return }
        var vertices: [MetalPointVertex] = []
        func addLine(_ a: SIMD3<Float>, _ b: SIMD3<Float>, color: SIMD4<Float>) {
            vertices.append(MetalPointVertex(position: a, normal: SIMD3<Float>(0, -1, 0), color: color))
            vertices.append(MetalPointVertex(position: b, normal: SIMD3<Float>(0, -1, 0), color: color))
        }

        if showGrid {
            let unit: Float = 0.1
            let floorY = bounds.max.y
            let center = bounds.center
            let extent = max(0.5, ceil(max(bounds.size.x, bounds.size.z) * 0.75 / unit) * unit)
            let gridColor = SIMD4<Float>(0.35, 0.43, 0.52, 0.28)
            let majorColor = SIMD4<Float>(0.42, 0.52, 0.62, 0.46)
            var offset: Float = -extent
            while offset <= extent + 0.0001 {
                let isMajor = abs(offset) < 0.0001 || abs(offset.truncatingRemainder(dividingBy: 0.5)) < 0.01
                let color = isMajor ? majorColor : gridColor
                addLine(SIMD3<Float>(center.x + offset, floorY, center.z - extent), SIMD3<Float>(center.x + offset, floorY, center.z + extent), color: color)
                addLine(SIMD3<Float>(center.x - extent, floorY, center.z + offset), SIMD3<Float>(center.x + extent, floorY, center.z + offset), color: color)
                offset += unit
            }
        }

        if let cropBox {
            let lo = cropBox.lower
            let hi = cropBox.upper
            let c = SIMD4<Float>(1.0, 0.56, 0.18, 0.95)
            let corners: [SIMD3<Float>] = [
                SIMD3<Float>(lo.x, lo.y, lo.z), SIMD3<Float>(hi.x, lo.y, lo.z),
                SIMD3<Float>(hi.x, hi.y, lo.z), SIMD3<Float>(lo.x, hi.y, lo.z),
                SIMD3<Float>(lo.x, lo.y, hi.z), SIMD3<Float>(hi.x, lo.y, hi.z),
                SIMD3<Float>(hi.x, hi.y, hi.z), SIMD3<Float>(lo.x, hi.y, hi.z)
            ]
            let edges = [(0,1),(1,2),(2,3),(3,0),(4,5),(5,6),(6,7),(7,4),(0,4),(1,5),(2,6),(3,7)]
            for (a, b) in edges {
                addLine(corners[a], corners[b], color: c)
            }
        }

        guard !vertices.isEmpty else { return }
        lineBuffer = device.makeBuffer(
            bytes: vertices,
            length: vertices.count * MemoryLayout<MetalPointVertex>.stride,
            options: .storageModeShared
        )
        lineVertexCount = vertices.count
    }

    // MARK: - Interaction

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastMouseLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        let dx = Float(event.locationInWindow.x - lastMouseLocation.x)
        let dy = Float(event.locationInWindow.y - lastMouseLocation.y)
        lastMouseLocation = event.locationInWindow
        yaw -= dx * 0.009
        pitch = min(max(pitch + dy * 0.009, -1.45), 1.45)
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        lastMouseLocation = event.locationInWindow
    }

    override func rightMouseDragged(with event: NSEvent) {
        let dx = Float(event.locationInWindow.x - lastMouseLocation.x)
        let dy = Float(event.locationInWindow.y - lastMouseLocation.y)
        lastMouseLocation = event.locationInWindow
        let basis = cameraBasis()
        let panScale = distance * 0.0014
        target -= basis.right * (dx * panScale)
        target -= basis.up * (dy * panScale)
        needsDisplay = true
    }

    override func otherMouseDown(with event: NSEvent) {
        rightMouseDown(with: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        rightMouseDragged(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        let delta = Float(event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.02 : event.scrollingDeltaY * 0.08)
        distance *= exp(-delta)
        distance = min(max(distance, sceneRadius * 0.7), sceneRadius * 14)
        needsDisplay = true
    }

    override func magnify(with event: NSEvent) {
        distance /= max(0.2, 1 + Float(event.magnification))
        distance = min(max(distance, sceneRadius * 0.7), sceneRadius * 14)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == "f" || event.charactersIgnoringModifiers == "F" {
            fitCamera(to: lastBounds)
            needsDisplay = true
        } else {
            super.keyDown(with: event)
        }
    }

    private func cameraBasis() -> (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>, eye: SIMD3<Float>) {
        let horizontal = distance * cos(pitch)
        let eye = target + SIMD3<Float>(
            horizontal * sin(yaw),
            -distance * sin(pitch),
            -horizontal * cos(yaw)
        )
        let forward = simd_normalize(target - eye)
        let worldUp = SIMD3<Float>(0, -1, 0)
        var right = simd_cross(forward, worldUp)
        if simd_length(right) < 1e-4 {
            right = SIMD3<Float>(1, 0, 0)
        } else {
            right = simd_normalize(right)
        }
        let up = simd_normalize(simd_cross(right, forward))
        return (right, up, forward, eye)
    }

    private func cameraMatrix() -> simd_float4x4 {
        let basis = cameraBasis()
        let eye = basis.eye
        let forward = basis.forward
        let right = basis.right
        let up = basis.up
        let zAxis = -forward

        let view = simd_float4x4(columns: (
            SIMD4<Float>(right.x, up.x, zAxis.x, 0),
            SIMD4<Float>(right.y, up.y, zAxis.y, 0),
            SIMD4<Float>(right.z, up.z, zAxis.z, 0),
            SIMD4<Float>(-simd_dot(right, eye), -simd_dot(up, eye), -simd_dot(zAxis, eye), 1)
        ))

        let fovY: Float = 42.0 * .pi / 180.0
        let aspect = max(Float(bounds.width / max(bounds.height, 1)), 0.2)
        let near = max(distance * 0.01, 0.002)
        let far = max(distance * 25, distance + sceneRadius * 6)
        let ys = 1 / tan(fovY * 0.5)
        let xs = ys / aspect
        let zs = far / (near - far)
        let wz = (near * far) / (near - far)
        let projection = simd_float4x4(columns: (
            SIMD4<Float>(xs, 0, 0, 0),
            SIMD4<Float>(0, ys, 0, 0),
            SIMD4<Float>(0, 0, zs, -1),
            SIMD4<Float>(0, 0, wz, 0)
        ))
        return projection * view
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        needsDisplay = true
    }

    func draw(in view: MTKView) {
        guard
            let commandQueue,
            let pipelineState,
            let renderPass = currentRenderPassDescriptor,
            let drawable = currentDrawable,
            let commandBuffer = commandQueue.makeCommandBuffer(),
            let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass)
        else { return }

        var mvp = cameraMatrix()
        var pointSize: Float = geometryIndexCount > 0 ? 1 : 2.2
        var lit: Float = isMeshGeometry ? 1 : 0
        encoder.setRenderPipelineState(pipelineState)
        if let depthState {
            encoder.setDepthStencilState(depthState)
        }
        encoder.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.stride, index: 1)
        encoder.setVertexBytes(&pointSize, length: MemoryLayout<Float>.stride, index: 2)
        encoder.setFragmentBytes(&lit, length: MemoryLayout<Float>.stride, index: 0)

        if let lineBuffer, lineVertexCount > 0 {
            lit = 0
            encoder.setFragmentBytes(&lit, length: MemoryLayout<Float>.stride, index: 0)
            pointSize = 1
            encoder.setVertexBytes(&pointSize, length: MemoryLayout<Float>.stride, index: 2)
            encoder.setVertexBuffer(lineBuffer, offset: 0, index: 0)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: lineVertexCount)
        }

        if let geometryBuffer, geometryVertexCount > 0 {
            lit = isMeshGeometry ? 1 : 0
            pointSize = isMeshGeometry ? 1 : 2.2
            encoder.setFragmentBytes(&lit, length: MemoryLayout<Float>.stride, index: 0)
            encoder.setVertexBytes(&pointSize, length: MemoryLayout<Float>.stride, index: 2)
            encoder.setVertexBuffer(geometryBuffer, offset: 0, index: 0)
            if let indexBuffer, geometryIndexCount > 0 {
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: geometryIndexCount,
                    indexType: .uint32,
                    indexBuffer: indexBuffer,
                    indexBufferOffset: 0
                )
            } else {
                encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: geometryVertexCount)
            }
        }

        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}
