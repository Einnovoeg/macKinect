import Foundation
import simd

struct ScanBounds {
    var min: SIMD3<Float>
    var max: SIMD3<Float>

    var center: SIMD3<Float> { (min + max) * 0.5 }
    var size: SIMD3<Float> { max - min }
    var radius: Float { Swift.max(simd_length(size) * 0.5, 0.005) }
    var dimensionsMillimeters: SIMD3<Float> { size * 1000 }
}

extension PointCloud {
    var bounds: ScanBounds? {
        guard let first = points.first else { return nil }
        var lo = SIMD3<Float>(Float(first.x), Float(first.y), Float(first.z))
        var hi = lo
        for p in points.dropFirst() {
            let v = SIMD3<Float>(Float(p.x), Float(p.y), Float(p.z))
            lo = simd_min(lo, v)
            hi = simd_max(hi, v)
        }
        return ScanBounds(min: lo, max: hi)
    }
}

private struct ScanVoxelKey: Hashable {
    let x: Int32
    let y: Int32
    let z: Int32
}

private struct ScanPointAccumulator {
    var x = 0.0
    var y = 0.0
    var z = 0.0
    var r = 0.0
    var g = 0.0
    var b = 0.0
    var count = 0.0
}

private func scanVoxelKeyLess(_ lhs: ScanVoxelKey, _ rhs: ScanVoxelKey) -> Bool {
    if lhs.x != rhs.x { return lhs.x < rhs.x }
    if lhs.y != rhs.y { return lhs.y < rhs.y }
    return lhs.z < rhs.z
}

enum ScanCleanup {
    /// Collapse points that fall into the same cube. Color and position are averaged.
    static func voxelDownsample(_ cloud: PointCloud, voxelSize: Double) -> PointCloud {
        guard voxelSize > 0, cloud.count > 1 else { return cloud }
        var accumulators: [ScanVoxelKey: ScanPointAccumulator] = [:]
        accumulators.reserveCapacity(min(cloud.count, 400_000))
        for p in cloud.points {
            let key = ScanVoxelKey(
                x: Int32(floor(p.x / voxelSize)),
                y: Int32(floor(p.y / voxelSize)),
                z: Int32(floor(p.z / voxelSize))
            )
            var acc = accumulators[key] ?? ScanPointAccumulator()
            acc.x += p.x
            acc.y += p.y
            acc.z += p.z
            acc.r += Double(p.r)
            acc.g += Double(p.g)
            acc.b += Double(p.b)
            acc.count += 1
            accumulators[key] = acc
        }
        var result: [PointCloud.Point] = []
        result.reserveCapacity(accumulators.count)
        // Sorted voxel keys keep output order, colors and later alignment stable
        // between runs on the same input cloud.
        for key in accumulators.keys.sorted(by: scanVoxelKeyLess) {
            guard let acc = accumulators[key] else { continue }
            let n = max(acc.count, 1)
            result.append(PointCloud.Point(
                x: acc.x / n,
                y: acc.y / n,
                z: acc.z / n,
                r: UInt8(min(255, max(0, (acc.r / n).rounded()))),
                g: UInt8(min(255, max(0, (acc.g / n).rounded()))),
                b: UInt8(min(255, max(0, (acc.b / n).rounded())))
            ))
        }
        return PointCloud(points: result)
    }

    /// Remove points that have too few neighbors inside `radius`.
    static func removeOutliers(_ cloud: PointCloud, radius: Double, minNeighbors: Int) -> PointCloud {
        guard radius > 0, minNeighbors > 0, cloud.count > minNeighbors else { return cloud }
        let cell = radius
        let invCell = 1.0 / cell
        var grid: [ScanVoxelKey: [Int]] = [:]
        grid.reserveCapacity(cloud.count / 2)
        for (index, p) in cloud.points.enumerated() {
            let key = ScanVoxelKey(
                x: Int32(floor(p.x * invCell)),
                y: Int32(floor(p.y * invCell)),
                z: Int32(floor(p.z * invCell))
            )
            grid[key, default: []].append(index)
        }

        let radiusSquared = radius * radius
        let neighborsToFind = minNeighbors
        var kept: [PointCloud.Point] = []
        kept.reserveCapacity(cloud.count)
        for (index, p) in cloud.points.enumerated() {
            let kx = Int32(floor(p.x * invCell))
            let ky = Int32(floor(p.y * invCell))
            let kz = Int32(floor(p.z * invCell))
            var found = 0
            search: for dz in -1...1 {
                for dy in -1...1 {
                    for dx in -1...1 {
                        guard let bucket = grid[ScanVoxelKey(x: kx + Int32(dx), y: ky + Int32(dy), z: kz + Int32(dz))] else { continue }
                        for other in bucket where other != index {
                            let q = cloud.points[other]
                            let ox = q.x - p.x
                            let oy = q.y - p.y
                            let oz = q.z - p.z
                            if ox * ox + oy * oy + oz * oz <= radiusSquared {
                                found += 1
                                if found >= neighborsToFind { break search }
                            }
                        }
                    }
                }
            }
            if found >= neighborsToFind {
                kept.append(p)
            }
        }
        return PointCloud(points: kept)
    }

    /// Fit the dominant horizontal plane and remove points close to it.
    static func removeDominantPlane(
        _ cloud: PointCloud,
        threshold: Double = 0.012
    ) -> (cloud: PointCloud, removed: Int) {
        guard cloud.count >= 200 else { return (cloud, 0) }
        let stride = max(1, cloud.count / 3500)
        let samples = stride == 1 ? cloud.points : cloud.points.enumerated().compactMap { $0.offset % stride == 0 ? $0.element : nil }
        guard samples.count >= 20 else { return (cloud, 0) }

        var state: UInt64 = 0x9E3779B97F4A7C15
        func nextRandom(_ upper: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(max(upper, 1)))
        }

        var bestNormal = SIMD3<Float>(0, 1, 0)
        var bestOffset: Double = 0
        var bestInliers = 0
        let thresholdSquared = threshold * threshold
        let maxIterations = min(260, max(90, samples.count / 10))

        for _ in 0..<maxIterations {
            let a = samples[nextRandom(samples.count)]
            let b = samples[nextRandom(samples.count)]
            let c = samples[nextRandom(samples.count)]
            let pa = SIMD3<Double>(a.x, a.y, a.z)
            let pb = SIMD3<Double>(b.x, b.y, b.z)
            let pc = SIMD3<Double>(c.x, c.y, c.z)
            let normal = simd_cross(pb - pa, pc - pa)
            let length = simd_length(normal)
            guard length > 1e-6 else { continue }
            let unit = normal / length
            guard abs(unit.y) > 0.55 else { continue }
            let d = -simd_dot(unit, pa)
            var inliers = 0
            for p in samples {
                let distance = unit.x * p.x + unit.y * p.y + unit.z * p.z + d
                if distance * distance <= thresholdSquared {
                    inliers += 1
                }
            }
            if inliers > bestInliers {
                bestInliers = inliers
                bestNormal = SIMD3<Float>(Float(unit.x), Float(unit.y), Float(unit.z))
                bestOffset = d
            }
        }

        guard bestInliers >= max(12, samples.count / 12) else { return (cloud, 0) }
        let unit = SIMD3<Double>(Double(bestNormal.x), Double(bestNormal.y), Double(bestNormal.z))
        var kept: [PointCloud.Point] = []
        kept.reserveCapacity(cloud.count)
        for p in cloud.points {
            let distance = unit.x * p.x + unit.y * p.y + unit.z * p.z + bestOffset
            if distance * distance > thresholdSquared {
                kept.append(p)
            }
        }
        return (PointCloud(points: kept), cloud.count - kept.count)
    }

    /// Keep only the largest connected cluster on a voxel grid.
    static func keepLargestComponent(_ cloud: PointCloud, voxelSize: Double = 0.012) -> (cloud: PointCloud, removed: Int) {
        guard cloud.count > 1, voxelSize > 0 else { return (cloud, 0) }
        var occupied = Set<ScanVoxelKey>()
        occupied.reserveCapacity(cloud.count / 2)
        for p in cloud.points {
            occupied.insert(ScanVoxelKey(
                x: Int32(floor(p.x / voxelSize)),
                y: Int32(floor(p.y / voxelSize)),
                z: Int32(floor(p.z / voxelSize))
            ))
        }
        var visited = Set<ScanVoxelKey>()
        var bestCluster = Set<ScanVoxelKey>()
        var bestClusterMinKey: ScanVoxelKey?
        let offsets: [(Int32, Int32, Int32)] = [
            (-1,-1,-1), (0,-1,-1), (1,-1,-1), (-1,0,-1), (0,0,-1), (1,0,-1), (-1,1,-1), (0,1,-1), (1,1,-1),
            (-1,-1,0), (0,-1,0), (1,-1,0), (-1,0,0), (1,0,0), (-1,1,0), (0,1,0), (1,1,0),
            (-1,-1,1), (0,-1,1), (1,-1,1), (-1,0,1), (0,0,1), (1,0,1), (-1,1,1), (0,1,1), (1,1,1)
        ]
        for start in occupied where !visited.contains(start) {
            var cluster = Set<ScanVoxelKey>()
            var queue: [ScanVoxelKey] = [start]
            visited.insert(start)
            var head = 0
            var clusterMinKey = start
            while head < queue.count {
                let current = queue[head]
                head += 1
                cluster.insert(current)
                if scanVoxelKeyLess(current, clusterMinKey) { clusterMinKey = current }
                for offset in offsets {
                    let neighbor = ScanVoxelKey(x: current.x + offset.0, y: current.y + offset.1, z: current.z + offset.2)
                    if occupied.contains(neighbor), !visited.contains(neighbor) {
                        visited.insert(neighbor)
                        queue.append(neighbor)
                    }
                }
            }
            let larger = cluster.count > bestCluster.count
            let tieBreak = cluster.count == bestCluster.count && (bestClusterMinKey.map { scanVoxelKeyLess(clusterMinKey, $0) } ?? true)
            if larger || tieBreak {
                bestCluster = cluster
                bestClusterMinKey = clusterMinKey
            }
        }
        guard !bestCluster.isEmpty, bestCluster.count < occupied.count else { return (cloud, 0) }
        let kept = cloud.points.filter { p in
            bestCluster.contains(ScanVoxelKey(
                x: Int32(floor(p.x / voxelSize)),
                y: Int32(floor(p.y / voxelSize)),
                z: Int32(floor(p.z / voxelSize))
            ))
        }
        return (PointCloud(points: kept), cloud.count - kept.count)
    }

    static func crop(_ cloud: PointCloud, min lo: SIMD3<Float>, max hi: SIMD3<Float>) -> PointCloud {
        let lower = simd_min(lo, hi)
        let upper = simd_max(lo, hi)
        let kept = cloud.points.filter { p in
            p.x >= Double(lower.x) && p.x <= Double(upper.x) &&
            p.y >= Double(lower.y) && p.y <= Double(upper.y) &&
            p.z >= Double(lower.z) && p.z <= Double(upper.z)
        }
        return PointCloud(points: kept)
    }
}

struct ScanMesh {
    struct Vertex {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
        var r: UInt8
        var g: UInt8
        var b: UInt8
    }

    var vertices: [Vertex]
    var indices: [UInt32]

    var triangleCount: Int { indices.count / 3 }
    var isEmpty: Bool { vertices.isEmpty || indices.isEmpty }

    var bounds: ScanBounds? {
        guard let first = vertices.first else { return nil }
        var lo = first.position
        var hi = lo
        for vertex in vertices.dropFirst() {
            lo = simd_min(lo, vertex.position)
            hi = simd_max(hi, vertex.position) // unslop-anything-ignore: vector maximum, not a greeting
        }
        return ScanBounds(min: lo, max: hi)
    }
}

/// Binary session storage for built meshes. This file is private to the app
/// so reopening a scan restores the exact mesh without rebuilding it; the
/// user-facing PLY, OBJ and STL exporters stay separate.
extension ScanMesh {
    static let sessionFileName = "scan-mesh.bin"
    private static let sessionMagic: [UInt8] = Array("MKMSH01\n".utf8)
    private static let sessionVertexSize = 27

    /// Write the mesh for session persistence. Layout (little endian): magic
    /// (8 bytes), vertexCount (UInt32), indexCount (UInt32), then per vertex
    /// position x/y/z (Float32), normal x/y/z (Float32), r/g/b (UInt8), then
    /// indexCount UInt32 triangle indices.
    func writeSessionFile(to url: URL) throws {
        guard let vertexCount = UInt32(exactly: vertices.count),
              let indexCount = UInt32(exactly: indices.count),
              indexCount % 3 == 0 else {
            throw Self.sessionFileError("The mesh cannot be saved: invalid vertex or triangle count.")
        }
        let headerSize = Self.sessionMagic.count + 8
        var data = Data(capacity: headerSize + vertices.count * Self.sessionVertexSize + indices.count * 4)
        data.append(contentsOf: Self.sessionMagic)
        Self.appendUInt32(vertexCount, to: &data)
        Self.appendUInt32(indexCount, to: &data)
        for vertex in vertices {
            let p = vertex.position
            let n = vertex.normal
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite,
                  n.x.isFinite, n.y.isFinite, n.z.isFinite else {
                throw Self.sessionFileError("The mesh cannot be saved: invalid vertex data.")
            }
            Self.appendFloat32(p.x, to: &data)
            Self.appendFloat32(p.y, to: &data)
            Self.appendFloat32(p.z, to: &data)
            Self.appendFloat32(n.x, to: &data)
            Self.appendFloat32(n.y, to: &data)
            Self.appendFloat32(n.z, to: &data)
            data.append(vertex.r)
            data.append(vertex.g)
            data.append(vertex.b)
        }
        for index in indices {
            guard index < vertexCount else {
                throw Self.sessionFileError("The mesh cannot be saved: a triangle references a missing vertex.")
            }
            Self.appendUInt32(index, to: &data)
        }
        try data.write(to: url, options: .atomic)
    }

    /// Read a mesh written by `writeSessionFile(to:)`. Invalid headers,
    /// truncated data, non-finite coordinates and out-of-range indices throw
    /// so callers can fall back to the saved point cloud.
    static func loadSessionFile(from url: URL) throws -> ScanMesh {
        let bytes = [UInt8](try Data(contentsOf: url))
        let magicLength = sessionMagic.count
        let headerLength = magicLength + 8
        guard bytes.count >= headerLength,
              Array(bytes[0..<magicLength]) == sessionMagic else {
            throw sessionFileError("The saved mesh file has an invalid header.")
        }
        var cursor = magicLength
        func readUInt32() throws -> UInt32 {
            guard cursor + 4 <= bytes.count else {
                throw sessionFileError("The saved mesh file is incomplete.")
            }
            let value = UInt32(bytes[cursor])
                | (UInt32(bytes[cursor + 1]) << 8)
                | (UInt32(bytes[cursor + 2]) << 16)
                | (UInt32(bytes[cursor + 3]) << 24)
            cursor += 4
            return value
        }
        let vertexCount = Int(try readUInt32())
        let indexCount = Int(try readUInt32())
        guard indexCount % 3 == 0 else {
            throw sessionFileError("The saved mesh file has an invalid triangle list.")
        }
        let bodySize = vertexCount * sessionVertexSize + indexCount * 4
        guard bytes.count >= headerLength + bodySize else {
            throw sessionFileError("The saved mesh file is incomplete.")
        }
        func readFloat() throws -> Float {
            Float(bitPattern: try readUInt32())
        }
        var vertices: [Vertex] = []
        vertices.reserveCapacity(vertexCount)
        for _ in 0..<vertexCount {
            let px = try readFloat(), py = try readFloat(), pz = try readFloat()
            let nx = try readFloat(), ny = try readFloat(), nz = try readFloat()
            guard px.isFinite, py.isFinite, pz.isFinite,
                  nx.isFinite, ny.isFinite, nz.isFinite else {
                throw sessionFileError("The saved mesh file contains invalid vertex data.")
            }
            let r = bytes[cursor], g = bytes[cursor + 1], b = bytes[cursor + 2]
            cursor += 3
            vertices.append(Vertex(
                position: SIMD3<Float>(px, py, pz),
                normal: SIMD3<Float>(nx, ny, nz),
                r: r, g: g, b: b
            ))
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(indexCount)
        let vertexLimit = UInt32(vertices.count)
        for _ in 0..<indexCount {
            let index = try readUInt32()
            guard index < vertexLimit else {
                throw sessionFileError("The saved mesh file references a missing vertex.")
            }
            indices.append(index)
        }
        return ScanMesh(vertices: vertices, indices: indices)
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func appendFloat32(_ value: Float, to data: inout Data) {
        appendUInt32(value.bitPattern, to: &data)
    }

    private static func sessionFileError(_ message: String) -> NSError {
        NSError(domain: "macKinectMesh", code: 9001, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private struct SurfaceNetCornerColor {
    var r = 0.0
    var g = 0.0
    var b = 0.0
    var count = 0.0
}

enum ScanMeshBuilder {
    /// Build a surface from the solid volume enclosed by the point cloud.
    /// This is a compact surface-nets implementation so meshing stays inside
    /// the app with no extra dependency.
    static func build(from cloud: PointCloud, voxelSize: Double, maxResolution: Int = 96) -> ScanMesh? {
        guard cloud.count >= 24, let bounds = cloud.bounds else { return nil }
        let maxExtent = max(Double(max(bounds.size.x, max(bounds.size.y, bounds.size.z))), 0.02)
        let limit = max(24, min(maxResolution, 128))
        let resolution = min(limit, 128)
        let h = max(voxelSize, maxExtent / Double(resolution))
        let nx = max(4, Int(ceil(Double(bounds.size.x) / h)) + 3)
        let ny = max(4, Int(ceil(Double(bounds.size.y) / h)) + 3)
        let nz = max(4, Int(ceil(Double(bounds.size.z) / h)) + 3)
        guard nx <= 140, ny <= 140, nz <= 140 else { return nil }
        let origin = SIMD3<Double>(Double(bounds.min.x) - h, Double(bounds.min.y) - h, Double(bounds.min.z) - h)

        let total = nx * ny * nz
        var state = [UInt8](repeating: 0, count: total)
        var cornerColors: [Int: SurfaceNetCornerColor] = [:]
        cornerColors.reserveCapacity(min(cloud.count * 2, 250_000))
        func gridIndex(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }

        for p in cloud.points {
            let x = min(max(Int(((p.x - origin.x) / h).rounded()), 1), nx - 2)
            let y = min(max(Int(((p.y - origin.y) / h).rounded()), 1), ny - 2)
            let z = min(max(Int(((p.z - origin.z) / h).rounded()), 1), nz - 2)
            let idx = gridIndex(x, y, z)
            state[idx] = 1
            var c = cornerColors[idx] ?? SurfaceNetCornerColor()
            c.r += Double(p.r)
            c.g += Double(p.g)
            c.b += Double(p.b)
            c.count += 1
            cornerColors[idx] = c
        }

        // Flood the outside so enclosed empty space becomes solid. A 6-neighbor
        // flood avoids leaking through diagonal shell contacts.
        var queue: [Int] = []
        queue.reserveCapacity(total / 4)
        func pushExterior(_ idx: Int) {
            if state[idx] == 0 {
                state[idx] = 2
                queue.append(idx)
            }
        }
        for z in 0..<nz {
            for y in 0..<ny {
                pushExterior(gridIndex(0, y, z))
                pushExterior(gridIndex(nx - 1, y, z))
            }
        }
        for z in 0..<nz {
            for x in 0..<nx {
                pushExterior(gridIndex(x, 0, z))
                pushExterior(gridIndex(x, ny - 1, z))
            }
        }
        for y in 0..<ny {
            for x in 0..<nx {
                pushExterior(gridIndex(x, y, 0))
                pushExterior(gridIndex(x, y, nz - 1))
            }
        }
        var head = 0
        while head < queue.count {
            let idx = queue[head]
            head += 1
            let x = idx % nx
            let y = (idx / nx) % ny
            let z = idx / (nx * ny)
            if x > 0 { pushExterior(gridIndex(x - 1, y, z)) }
            if x + 1 < nx { pushExterior(gridIndex(x + 1, y, z)) }
            if y > 0 { pushExterior(gridIndex(x, y - 1, z)) }
            if y + 1 < ny { pushExterior(gridIndex(x, y + 1, z)) }
            if z > 0 { pushExterior(gridIndex(x, y, z - 1)) }
            if z + 1 < nz { pushExterior(gridIndex(x, y, z + 1)) }
        }

        @inline(__always) func solid(_ x: Int, _ y: Int, _ z: Int) -> Bool {
            state[gridIndex(x, y, z)] != 2
        }

        let cellX = nx - 1
        let cellY = ny - 1
        let cellZ = nz - 1
        var cellVertex = [Int32](repeating: -1, count: cellX * cellY * cellZ)
        func cellIndex(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * cellY + y) * cellX + x }
        var vertices: [ScanMesh.Vertex] = []
        vertices.reserveCapacity(total / 6)
        let cornerOffsets: [(Int, Int, Int)] = [
            (0,0,0), (1,0,0), (0,1,0), (1,1,0),
            (0,0,1), (1,0,1), (0,1,1), (1,1,1)
        ]
        let edgePairs: [(Int, Int)] = [
            (0,1), (2,3), (4,5), (6,7),
            (0,2), (1,3), (4,6), (5,7),
            (0,4), (1,5), (2,6), (3,7)
        ]
        for z in 0..<cellZ {
            for y in 0..<cellY {
                for x in 0..<cellX {
                    var masks = [Bool](repeating: false, count: 8)
                    var solidCount = 0
                    for (i, off) in cornerOffsets.enumerated() {
                        let value = solid(x + off.0, y + off.1, z + off.2)
                        masks[i] = value
                        if value { solidCount += 1 }
                    }
                    guard solidCount > 0, solidCount < 8 else { continue }
                    var sum = SIMD3<Double>(0, 0, 0)
                    var crossings = 0.0
                    for (a, b) in edgePairs where masks[a] != masks[b] {
                        let pa = SIMD3<Double>(Double(x + cornerOffsets[a].0), Double(y + cornerOffsets[a].1), Double(z + cornerOffsets[a].2))
                        let pb = SIMD3<Double>(Double(x + cornerOffsets[b].0), Double(y + cornerOffsets[b].1), Double(z + cornerOffsets[b].2))
                        sum += (pa + pb) * 0.5
                        crossings += 1
                    }
                    guard crossings > 0 else { continue }
                    let avg = sum / crossings
                    let world = SIMD3<Float>(
                        Float(origin.x + avg.x * h),
                        Float(origin.y + avg.y * h),
                        Float(origin.z + avg.z * h)
                    )
                    var color = SurfaceNetCornerColor()
                    for (i, off) in cornerOffsets.enumerated() where masks[i] {
                        if let c = cornerColors[gridIndex(x + off.0, y + off.1, z + off.2)] {
                            color.r += c.r
                            color.g += c.g
                            color.b += c.b
                            color.count += c.count
                        }
                    }
                    let denom = max(color.count, 1)
                    let vertex = ScanMesh.Vertex(
                        position: world,
                        normal: SIMD3<Float>(0, 1, 0),
                        r: UInt8(min(255, max(0, (color.r / denom).rounded()))),
                        g: UInt8(min(255, max(0, (color.g / denom).rounded()))),
                        b: UInt8(min(255, max(0, (color.b / denom).rounded())))
                    )
                    cellVertex[cellIndex(x, y, z)] = Int32(vertices.count)
                    vertices.append(vertex)
                }
            }
        }

        var indices: [UInt32] = []
        func addQuad(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, outward: SIMD3<Float>) {
            guard a >= 0, b >= 0, c >= 0, d >= 0 else { return }
            let ia = Int(a), ib = Int(b), ic = Int(c), id = Int(d)
            let va = vertices[ia].position
            let vb = vertices[ib].position
            let vc = vertices[ic].position
            let normal = simd_cross(vb - va, vc - va)
            if simd_dot(normal, outward) >= 0 {
                indices.append(contentsOf: [UInt32(ia), UInt32(ib), UInt32(ic), UInt32(ia), UInt32(ic), UInt32(id)])
            } else {
                indices.append(contentsOf: [UInt32(ia), UInt32(ic), UInt32(ib), UInt32(ia), UInt32(id), UInt32(ic)])
            }
        }

        // Edges along X.
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<cellX {
                    let start = solid(x, y, z)
                    let end = solid(x + 1, y, z)
                    guard start != end, y >= 1, z >= 1, y < cellY, z < cellZ else { continue }
                    let outward = SIMD3<Float>(start ? 1 : -1, 0, 0)
                    addQuad(
                        cellVertex[cellIndex(x, y - 1, z - 1)],
                        cellVertex[cellIndex(x, y, z - 1)],
                        cellVertex[cellIndex(x, y, z)],
                        cellVertex[cellIndex(x, y - 1, z)],
                        outward: outward
                    )
                }
            }
        }
        // Edges along Y.
        for z in 0..<nz {
            for y in 0..<cellY {
                for x in 0..<nx {
                    let start = solid(x, y, z)
                    let end = solid(x, y + 1, z)
                    guard start != end, x >= 1, z >= 1, x < cellX, z < cellZ else { continue }
                    let outward = SIMD3<Float>(0, start ? 1 : -1, 0)
                    addQuad(
                        cellVertex[cellIndex(x - 1, y, z - 1)],
                        cellVertex[cellIndex(x - 1, y, z)],
                        cellVertex[cellIndex(x, y, z)],
                        cellVertex[cellIndex(x, y, z - 1)],
                        outward: outward
                    )
                }
            }
        }
        // Edges along Z.
        for z in 0..<cellZ {
            for y in 0..<ny {
                for x in 0..<nx {
                    let start = solid(x, y, z)
                    let end = solid(x, y, z + 1)
                    guard start != end, x >= 1, y >= 1, x < cellX, y < cellY else { continue }
                    let outward = SIMD3<Float>(0, 0, start ? 1 : -1)
                    addQuad(
                        cellVertex[cellIndex(x - 1, y - 1, z)],
                        cellVertex[cellIndex(x, y - 1, z)],
                        cellVertex[cellIndex(x, y, z)],
                        cellVertex[cellIndex(x - 1, y, z)],
                        outward: outward
                    )
                }
            }
        }
        guard vertices.count >= 3, indices.count >= 3 else { return nil }
        var mesh = ScanMesh(vertices: vertices, indices: indices)
        computeNormals(&mesh)
        return mesh
    }

    static func smooth(_ mesh: ScanMesh, iterations: Int = 2, strength: Float = 0.5) -> ScanMesh {
        guard !mesh.isEmpty, iterations > 0 else { return mesh }
        var result = mesh
        for _ in 0..<iterations {
            var sums = [SIMD3<Float>](repeating: .zero, count: result.vertices.count)
            var counts = [Float](repeating: 0, count: result.vertices.count)
            for i in stride(from: 0, to: result.indices.count, by: 3) {
                let a = Int(result.indices[i])
                let b = Int(result.indices[i + 1])
                let c = Int(result.indices[i + 2])
                let pa = result.vertices[a].position
                let pb = result.vertices[b].position
                let pc = result.vertices[c].position
                sums[a] += pb + pc; counts[a] += 2
                sums[b] += pa + pc; counts[b] += 2
                sums[c] += pa + pb; counts[c] += 2
            }
            for i in 0..<result.vertices.count where counts[i] > 0 {
                let average = sums[i] / counts[i]
                result.vertices[i].position += (average - result.vertices[i].position) * strength
            }
        }
        computeNormals(&result)
        return result
    }

    static func computeNormals(_ mesh: inout ScanMesh) {
        var accum = [SIMD3<Float>](repeating: .zero, count: mesh.vertices.count)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = Int(mesh.indices[i])
            let b = Int(mesh.indices[i + 1])
            let c = Int(mesh.indices[i + 2])
            let normal = simd_cross(
                mesh.vertices[b].position - mesh.vertices[a].position,
                mesh.vertices[c].position - mesh.vertices[a].position
            )
            accum[a] += normal
            accum[b] += normal
            accum[c] += normal
        }
        for i in 0..<mesh.vertices.count {
            let length = simd_length(accum[i])
            mesh.vertices[i].normal = length > 1e-9 ? accum[i] / length : SIMD3<Float>(0, 1, 0)
        }
    }
}

enum ScanExportContent: String, CaseIterable, Identifiable {
    case pointCloud
    case mesh

    var id: String { rawValue }
    var title: String { self == .pointCloud ? "Point cloud" : "Mesh" }
}

enum ScanExportFormat: String, CaseIterable, Identifiable {
    case plyBinary
    case plyAscii
    case obj
    case stl
    case xyz

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plyBinary: return "PLY Binary"
        case .plyAscii: return "PLY ASCII"
        case .obj: return "Wavefront OBJ"
        case .stl: return "STL Binary"
        case .xyz: return "XYZ Point Cloud"
        }
    }

    var fileExtension: String {
        switch self {
        case .plyBinary, .plyAscii: return "ply"
        case .obj: return "obj"
        case .stl: return "stl"
        case .xyz: return "xyz"
        }
    }

    var supportsPointCloud: Bool { self != .stl }
    var supportsMesh: Bool { self != .xyz }

    static func formats(for content: ScanExportContent) -> [ScanExportFormat] {
        allCases.filter { content == .pointCloud ? $0.supportsPointCloud : $0.supportsMesh }
    }
}

enum ScanExportUnit: String, CaseIterable, Identifiable {
    case meters
    case millimeters
    case centimeters

    var id: String { rawValue }

    var title: String {
        switch self {
        case .meters: return "Meters"
        case .millimeters: return "Millimeters"
        case .centimeters: return "Centimeters"
        }
    }

    var scale: Double {
        switch self {
        case .meters: return 1
        case .millimeters: return 1000
        case .centimeters: return 100
        }
    }
}

enum ScanExporter {
    static func write(
        cloud: PointCloud?,
        mesh: ScanMesh?,
        content: ScanExportContent,
        format: ScanExportFormat,
        unit: ScanExportUnit,
        includeColor: Bool,
        to url: URL
    ) throws {
        let scale = unit.scale
        switch content {
        case .pointCloud:
            guard let cloud, !cloud.isEmpty else { throw exportError("There is no point cloud to export.") }
            switch format {
            case .plyAscii: try writePointPLYAscii(cloud, scale: scale, includeColor: includeColor, to: url)
            case .plyBinary: try writePointPLYBinary(cloud, scale: scale, includeColor: includeColor, to: url)
            case .obj: try writePointOBJ(cloud, scale: scale, includeColor: includeColor, to: url)
            case .xyz: try writeXYZ(cloud, scale: scale, includeColor: includeColor, to: url)
            case .stl: throw exportError("STL needs a triangle mesh.")
            }
        case .mesh:
            guard let mesh, !mesh.isEmpty else { throw exportError("Build a mesh before exporting mesh formats.") }
            switch format {
            case .plyAscii: try writeMeshPLYAscii(mesh, scale: scale, includeColor: includeColor, to: url)
            case .plyBinary: try writeMeshPLYBinary(mesh, scale: scale, includeColor: includeColor, to: url)
            case .obj: try writeMeshOBJ(mesh, scale: scale, includeColor: includeColor, to: url)
            case .stl: try writeBinarySTL(mesh, scale: scale, to: url)
            case .xyz: throw exportError("XYZ needs a point cloud.")
            }
        }
    }

    private static func exportError(_ message: String) -> NSError {
        NSError(domain: "ScanExporter", code: 5001, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func writePointPLYAscii(_ cloud: PointCloud, scale: Double, includeColor: Bool, to url: URL) throws {
        var header = "ply\nformat ascii 1.0\nelement vertex \(cloud.count)\nproperty float x\nproperty float y\nproperty float z\n"
        if includeColor { header += "property uchar red\nproperty uchar green\nproperty uchar blue\n" }
        header += "end_header\n"
        var body = String()
        body.reserveCapacity(cloud.count * 28)
        for p in cloud.points {
            body += String(format: "%.6f %.6f %.6f", p.x * scale, p.y * scale, p.z * scale)
            if includeColor { body += " \(p.r) \(p.g) \(p.b)" }
            body += "\n"
        }
        try (header + body).write(to: url, atomically: true, encoding: .ascii)
    }

    private static func writePointPLYBinary(_ cloud: PointCloud, scale: Double, includeColor: Bool, to url: URL) throws {
        var header = "ply\nformat binary_little_endian 1.0\nelement vertex \(cloud.count)\nproperty float x\nproperty float y\nproperty float z\n"
        if includeColor { header += "property uchar red\nproperty uchar green\nproperty uchar blue\n" }
        header += "end_header\n"
        var data = Data(header.utf8)
        data.reserveCapacity(data.count + cloud.count * (includeColor ? 15 : 12))
        for p in cloud.points {
            var x = Float(p.x * scale), y = Float(p.y * scale), z = Float(p.z * scale)
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &y) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &z) { data.append(contentsOf: $0) }
            if includeColor {
                data.append(p.r); data.append(p.g); data.append(p.b)
            }
        }
        try data.write(to: url, options: .atomic)
    }

    private static func writePointOBJ(_ cloud: PointCloud, scale: Double, includeColor: Bool, to url: URL) throws {
        var body = "# macKinect point cloud\n"
        body.reserveCapacity(cloud.count * 42)
        for p in cloud.points {
            body += String(format: "v %.6f %.6f %.6f", p.x * scale, p.y * scale, p.z * scale)
            if includeColor {
                body += String(format: " %.5f %.5f %.5f", Double(p.r) / 255, Double(p.g) / 255, Double(p.b) / 255)
            }
            body += "\n"
        }
        try body.write(to: url, atomically: true, encoding: .ascii)
    }

    private static func writeXYZ(_ cloud: PointCloud, scale: Double, includeColor: Bool, to url: URL) throws {
        var body = String()
        body.reserveCapacity(cloud.count * 36)
        for p in cloud.points {
            body += String(format: "%.6f %.6f %.6f", p.x * scale, p.y * scale, p.z * scale)
            if includeColor { body += " \(p.r) \(p.g) \(p.b)" }
            body += "\n"
        }
        try body.write(to: url, atomically: true, encoding: .ascii)
    }

    private static func writeMeshPLYAscii(_ mesh: ScanMesh, scale: Double, includeColor: Bool, to url: URL) throws {
        var header = "ply\nformat ascii 1.0\nelement vertex \(mesh.vertices.count)\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\n"
        if includeColor { header += "property uchar red\nproperty uchar green\nproperty uchar blue\n" }
        header += "element face \(mesh.triangleCount)\nproperty list uchar int vertex_indices\nend_header\n"
        var body = String()
        body.reserveCapacity(mesh.vertices.count * 54 + mesh.triangleCount * 18)
        for v in mesh.vertices {
            body += String(format: "%.6f %.6f %.6f %.5f %.5f %.5f", v.position.x * Float(scale), v.position.y * Float(scale), v.position.z * Float(scale), v.normal.x, v.normal.y, v.normal.z)
            if includeColor { body += " \(v.r) \(v.g) \(v.b)" }
            body += "\n"
        }
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            body += "3 \(mesh.indices[i]) \(mesh.indices[i + 1]) \(mesh.indices[i + 2])\n"
        }
        try (header + body).write(to: url, atomically: true, encoding: .ascii)
    }

    private static func writeMeshPLYBinary(_ mesh: ScanMesh, scale: Double, includeColor: Bool, to url: URL) throws {
        var header = "ply\nformat binary_little_endian 1.0\nelement vertex \(mesh.vertices.count)\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\n"
        if includeColor { header += "property uchar red\nproperty uchar green\nproperty uchar blue\n" }
        header += "element face \(mesh.triangleCount)\nproperty list uchar int vertex_indices\nend_header\n"
        var data = Data(header.utf8)
        let vertexBytes = includeColor ? 27 : 24
        data.reserveCapacity(data.count + mesh.vertices.count * vertexBytes + mesh.triangleCount * 13)
        for v in mesh.vertices {
            var x = v.position.x * Float(scale), y = v.position.y * Float(scale), z = v.position.z * Float(scale)
            var nx = v.normal.x, ny = v.normal.y, nz = v.normal.z
            withUnsafeBytes(of: &x) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &y) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &z) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &nx) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &ny) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &nz) { data.append(contentsOf: $0) }
            if includeColor { data.append(v.r); data.append(v.g); data.append(v.b) }
        }
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            data.append(3)
            var a = Int32(mesh.indices[i]), b = Int32(mesh.indices[i + 1]), c = Int32(mesh.indices[i + 2])
            withUnsafeBytes(of: &a) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &b) { data.append(contentsOf: $0) }
            withUnsafeBytes(of: &c) { data.append(contentsOf: $0) }
        }
        try data.write(to: url, options: .atomic)
    }

    private static func writeMeshOBJ(_ mesh: ScanMesh, scale: Double, includeColor: Bool, to url: URL) throws {
        var body = "# macKinect mesh\n"
        body.reserveCapacity(mesh.vertices.count * 74 + mesh.triangleCount * 30)
        for v in mesh.vertices {
            body += String(format: "v %.6f %.6f %.6f", v.position.x * Float(scale), v.position.y * Float(scale), v.position.z * Float(scale))
            if includeColor {
                body += String(format: " %.5f %.5f %.5f", Double(v.r) / 255, Double(v.g) / 255, Double(v.b) / 255)
            }
            body += "\n"
            body += String(format: "vn %.5f %.5f %.5f\n", v.normal.x, v.normal.y, v.normal.z)
        }
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.indices[i] + 1
            let b = mesh.indices[i + 1] + 1
            let c = mesh.indices[i + 2] + 1
            body += "f \(a)//\(a) \(b)//\(b) \(c)//\(c)\n"
        }
        try body.write(to: url, atomically: true, encoding: .ascii)
    }

    private static func writeBinarySTL(_ mesh: ScanMesh, scale: Double, to url: URL) throws {
        var data = Data(repeating: 0, count: 80)
        let header = Data("macKinect binary STL".utf8)
        data.replaceSubrange(0..<header.count, with: header)
        var count = UInt32(mesh.triangleCount)
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        data.reserveCapacity(data.count + mesh.triangleCount * 50)
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = mesh.vertices[Int(mesh.indices[i])]
            let b = mesh.vertices[Int(mesh.indices[i + 1])]
            let c = mesh.vertices[Int(mesh.indices[i + 2])]
            var normal = simd_cross(b.position - a.position, c.position - a.position)
            let length = simd_length(normal)
            if length > 1e-9 { normal /= length }
            let components: [Float] = [
                normal.x, normal.y, normal.z,
                a.position.x * Float(scale), a.position.y * Float(scale), a.position.z * Float(scale),
                b.position.x * Float(scale), b.position.y * Float(scale), b.position.z * Float(scale),
                c.position.x * Float(scale), c.position.y * Float(scale), c.position.z * Float(scale)
            ]
            for value in components {
                var v = value
                withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
            }
            data.append(contentsOf: [0, 0])
        }
        try data.write(to: url, options: .atomic)
    }
}
