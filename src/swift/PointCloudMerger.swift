import Accelerate
import Foundation
import simd

/// Configuration for ICP registration.
struct ICPConfig {
    /// Maximum number of iterations.
    var maxIterations: Int = 50
    /// Convergence threshold: stop when mean error reduction is below this.
    var tolerance: Double = 1e-6
    /// Distance threshold for valid correspondences.
    var distanceThreshold: Double = 0.1
    /// Sample size for stochastic variants (0 = use all points).
    var sampleSize: Int = 0
}

/// Result of ICP registration.
struct ICPRegistrationResult {
    let transformed: PointCloud
    let transform: (rotation: simd_double3x3, translation: simd_double3)
    let meanError: Double
    let iterations: Int
    let converged: Bool
}

/// PointCloudMerger provides utilities for merging multiple point clouds
/// using ICP (Iterative Closest Point) registration to align consecutive
/// frames into a single global coordinate system.
enum PointCloudMerger {

    /// Default ICP configuration.
    static var icpConfig = ICPConfig()

    /// Align one cloud to another and return the transform that moves the
    /// original source into the target coordinate system. The centroid offset
    /// is used as the starting guess before ICP refines rotation and translation.
    static func register(
        source: PointCloud,
        target: PointCloud,
        config: ICPConfig
    ) -> ICPRegistrationResult? {
        guard !source.isEmpty, !target.isEmpty else { return nil }
        let srcCentroid = centroid(of: source)
        let tgtCentroid = centroid(of: target)
        let delta = simd_double3(tgtCentroid.x - srcCentroid.x, tgtCentroid.y - srcCentroid.y, tgtCentroid.z - srcCentroid.z)
        let shifted = PointCloud(points: source.points.map { p in
            PointCloud.Point(x: p.x + delta.x, y: p.y + delta.y, z: p.z + delta.z, r: p.r, g: p.g, b: p.b)
        })
        guard let icp = runICP(source: shifted, target: target, config: config) else { return nil }
        let rotation = icp.transform.rotation
        let translation = rotation * delta + icp.transform.translation
        let transformed = transformCloud(source, rotation: rotation, translation: translation)
        return ICPRegistrationResult(
            transformed: transformed,
            transform: (rotation: rotation, translation: translation),
            meanError: icp.meanError,
            iterations: icp.iterations,
            converged: icp.converged
        )
    }

    /// Apply a rigid transform to a cloud.
    static func applyTransform(
        _ cloud: PointCloud,
        rotation: simd_double3x3,
        translation: simd_double3
    ) -> PointCloud {
        transformCloud(cloud, rotation: rotation, translation: translation)
    }

    /// Merge a sequence of point clouds by aligning each frame to the previous
    /// one using ICP registration. Falls back to centroid alignment if ICP
    /// fails, and to concatenation when fewer than two clouds are provided.
    static func mergeConsecutive(_ clouds: [PointCloud], useICP: Bool = true) throws -> PointCloud {
        try mergeConsecutiveWithStatus(clouds, useICP: useICP).cloud
    }

    /// Same as `mergeConsecutive`, but also reports whether every frame after
    /// the first was actually aligned by ICP. `registered` is false when ICP
    /// was disabled or any frame fell back to centroid-only alignment.
    static func mergeConsecutiveWithStatus(
        _ clouds: [PointCloud],
        useICP: Bool = true
    ) throws -> (cloud: PointCloud, registered: Bool) {
        guard !clouds.isEmpty else {
            return (PointCloud(points: []), false)
        }

        if clouds.count == 1 {
            return (clouds[0], false)
        }

        var result = clouds[0]
        var allRegistered = useICP

        for i in 1..<clouds.count {
            let next = clouds[i]
            let aligned: PointCloud

            if useICP {
                // First align centroids as ICP needs reasonably close initial poses
                let centroidAligned = alignToReference(cloud: next, reference: result)
                if let icpResult = runICP(source: centroidAligned, target: result, config: icpConfig) {
                    aligned = icpResult.transformed
                } else {
                    // ICP failed, fall back to centroid alignment
                    aligned = centroidAligned
                    allRegistered = false
                }
            } else {
                aligned = alignToReference(cloud: next, reference: result)
            }

            result.points.append(contentsOf: aligned.points)
        }

        return (result, allRegistered)
    }

    // MARK: - ICP Registration

    /// Run ICP to align source cloud to target. Returns nil if ICP fails.
    private static func runICP(source: PointCloud, target: PointCloud, config: ICPConfig) -> ICPRegistrationResult? {
        guard !source.points.isEmpty && !target.points.isEmpty else { return nil }

        // Build k-d tree for target for efficient nearest neighbor search
        let kdTree = KDTree(points: target.points.map { simd_double3($0.x, $0.y, $0.z) })

        var currentCloud = source
        var prevError = Double.infinity
        var converged = false
        var finalIterations = 0
        var totalTransform = simd_double3x3(diagonal: simd_double3(1, 1, 1))
        var totalTranslation = simd_double3(0, 0, 0)
        var appliedTransform = false

        for iteration in 0..<config.maxIterations {
            finalIterations = iteration + 1

            // Find correspondences
            var correspondences: [(source: simd_double3, target: simd_double3)] = []
            var totalError = 0.0

            let sample: [PointCloud.Point]
            if config.sampleSize > 0 && currentCloud.points.count > config.sampleSize {
                sample = Array(currentCloud.points.shuffled().prefix(config.sampleSize))
            } else {
                sample = currentCloud.points
            }

            for pt in sample {
                let srcPt = simd_double3(pt.x, pt.y, pt.z)
                if let (nearest, distance) = kdTree.nearest(to: srcPt) {
                    if distance < config.distanceThreshold {
                        correspondences.append((source: srcPt, target: nearest))
                        totalError += distance * distance
                    }
                }
            }

            guard !correspondences.isEmpty else { break }

            let meanError = totalError / Double(correspondences.count)

            // Check convergence
            if prevError - meanError < config.tolerance {
                converged = true
                break
            }
            prevError = meanError

            // Compute optimal transformation using SVD
            if let (rotation, translation) = computeRigidTransform(correspondences) {
                // Apply transformation
                currentCloud = transformCloud(currentCloud, rotation: rotation, translation: translation)
                totalTransform = rotation * totalTransform
                totalTranslation = rotation * totalTranslation + translation
                appliedTransform = true
            } else {
                break
            }
        }

        // Fewer than three usable correspondences means no rigid transform was
        // found. Report failure so the caller falls back to centroid alignment
        // and does not label the session as registered.
        guard appliedTransform else { return nil }

        return ICPRegistrationResult(
            transformed: currentCloud,
            transform: (rotation: totalTransform, translation: totalTranslation),
            meanError: prevError,
            iterations: finalIterations,
            converged: converged
        )
    }

    /// Compute optimal rigid transformation (R + t) using the Kabsch
    /// algorithm. H = sum(source * target^T) is decomposed with a 3x3 Jacobi
    /// eigendecomposition so the result is a proper rotation (det(R) = +1).
    private static func computeRigidTransform(
        _ correspondences: [(source: simd_double3, target: simd_double3)]
    ) -> (rotation: simd_double3x3, translation: simd_double3)? {

        // Three non-collinear point pairs are needed to determine a unique
        // 3D rotation. Fewer pairs fall back to centroid alignment in runICP.
        guard correspondences.count >= 3 else { return nil }
        let n = Double(correspondences.count)

        // Compute centroids
        var srcCentroid = simd_double3(0, 0, 0)
        var tgtCentroid = simd_double3(0, 0, 0)

        for c in correspondences {
            srcCentroid += c.source
            tgtCentroid += c.target
        }
        srcCentroid /= n
        tgtCentroid /= n

        // H[row][column] = sum((source - srcCentroid)[row] * (target - tgtCentroid)[column])
        var H = [[Double]](repeating: [0.0, 0.0, 0.0], count: 3)
        for c in correspondences {
            let sourceCentered = c.source - srcCentroid
            let targetCentered = c.target - tgtCentroid
            let src = [Double(sourceCentered.x), Double(sourceCentered.y), Double(sourceCentered.z)]
            let tgt = [Double(targetCentered.x), Double(targetCentered.y), Double(targetCentered.z)]
            for row in 0..<3 {
                for column in 0..<3 {
                    H[row][column] += src[row] * tgt[column]
                }
            }
        }

        // Right singular vectors are the eigenvectors of H^T * H.
        var covariance = [[Double]](repeating: [0.0, 0.0, 0.0], count: 3)
        for row in 0..<3 {
            for column in 0..<3 {
                covariance[row][column] = (0..<3).reduce(0.0) { partial, index in
                    partial + H[index][row] * H[index][column]
                }
            }
        }

        let eigen = symmetricEigen3x3(covariance)
        let order = [0, 1, 2].sorted { eigen.values[$0] > eigen.values[$1] }
        let sortedVectors = order.map { index in
            [eigen.vectors[0][index], eigen.vectors[1][index], eigen.vectors[2][index]]
        }

        // Left singular vectors are the normalized columns of H * V.
        let v0 = simd_double3(sortedVectors[0][0], sortedVectors[0][1], sortedVectors[0][2])
        let v1 = simd_double3(sortedVectors[1][0], sortedVectors[1][1], sortedVectors[1][2])
        let v2 = simd_double3(sortedVectors[2][0], sortedVectors[2][1], sortedVectors[2][2])

        func multiplyH(_ vector: simd_double3) -> simd_double3 {
            simd_double3(
                H[0][0] * vector.x + H[0][1] * vector.y + H[0][2] * vector.z,
                H[1][0] * vector.x + H[1][1] * vector.y + H[1][2] * vector.z,
                H[2][0] * vector.x + H[2][1] * vector.y + H[2][2] * vector.z
            )
        }

        let b0 = multiplyH(v0)
        let sigma0 = simd_length(b0)
        guard sigma0 > 1e-9 else { return nil }
        let u0 = b0 / sigma0

        // Re-orthogonalize the second singular vector to avoid numerical drift.
        let b1Raw = multiplyH(v1)
        let b1 = b1Raw - u0 * simd_dot(b1Raw, u0)
        let sigma1 = simd_length(b1)
        guard sigma1 > 1e-9 else { return nil }
        let u1 = b1 / sigma1
        let u2 = simd_cross(u0, u1)

        let V = simd_double3x3(columns: (v0, v1, v2))
        let U = simd_double3x3(columns: (u0, u1, u2))

        // Kabsch solution R = V * U^T. Flip the last axis if the raw
        // decomposition contains a reflection instead of a rotation.
        var R = V * U.transpose
        if R.determinant < 0 {
            let correction = simd_double3x3(diagonal: simd_double3(1, 1, -1))
            R = V * correction * U.transpose
        }

        let t = tgtCentroid - R * srcCentroid
        return (rotation: R, translation: t)
    }

    /// Apply rigid transformation to a point cloud.
    private static func transformCloud(
        _ cloud: PointCloud,
        rotation: simd_double3x3,
        translation: simd_double3
    ) -> PointCloud {
        let transformedPoints = cloud.points.map { pt -> PointCloud.Point in
            let p = simd_double3(pt.x, pt.y, pt.z)
            let transformed = rotation * p + translation
            return PointCloud.Point(
                x: transformed.x,
                y: transformed.y,
                z: transformed.z,
                r: pt.r,
                g: pt.g,
                b: pt.b
            )
        }
        return PointCloud(points: transformedPoints)
    }

    // MARK: - Centroid alignment (fallback)

    /// Compute the centroid (average position) of a point cloud.
    private static func centroid(of cloud: PointCloud) -> (x: Double, y: Double, z: Double) {
        guard !cloud.points.isEmpty else { return (0, 0, 0) }
        let n = Double(cloud.points.count)
        let sx = cloud.points.reduce(0.0) { $0 + $1.x }
        let sy = cloud.points.reduce(0.0) { $0 + $1.y }
        let sz = cloud.points.reduce(0.0) { $0 + $1.z }
        return (sx / n, sy / n, sz / n)
    }

    /// Align `cloud` to `reference` by translating so their centroids coincide.
    /// This is the simplest viable registration: it removes translational offset
    /// between consecutive scan frames without attempting rotation correction.
    private static func alignToReference(cloud: PointCloud, reference: PointCloud) -> PointCloud {
        let refCentroid = centroid(of: reference)
        let srcCentroid = centroid(of: cloud)

        let dx = refCentroid.x - srcCentroid.x
        let dy = refCentroid.y - srcCentroid.y
        let dz = refCentroid.z - srcCentroid.z

        let alignedPoints = cloud.points.map { pt -> PointCloud.Point in
            PointCloud.Point(
                x: pt.x + dx,
                y: pt.y + dy,
                z: pt.z + dz,
                r: pt.r,
                g: pt.g,
                b: pt.b
            )
        }

        return PointCloud(points: alignedPoints)
    }
}

// MARK: - KD-Tree for nearest neighbor search

/// Simple k-d tree for 3D point nearest neighbor queries.
private struct KDTree {
    struct Node {
        let point: simd_double3
        let axis: Int
        var left: Int?
        var right: Int?
    }

    let nodes: [Node]

    init(points: [simd_double3]) {
        self.nodes = KDTree.build(points: points, depth: 0)
    }

    private static func build(points: [simd_double3], depth: Int) -> [Node] {
        guard !points.isEmpty else { return [] }

        let axis = depth % 3
        let sorted = points.sorted { $0[axis] < $1[axis] }
        let median = sorted.count / 2

        // Child indices returned by the recursive calls are relative to the
        // child array, so shift them by the child's position in this array.
        let leftPoints = Array(sorted[..<median])
        let rightPoints = Array(sorted[(median + 1)...])
        let leftNodes = build(points: leftPoints, depth: depth + 1)
        let rightNodes = build(points: rightPoints, depth: depth + 1)

        var nodes: [Node] = [
            Node(point: sorted[median], axis: axis, left: nil, right: nil)
        ]
        nodes.reserveCapacity(1 + leftNodes.count + rightNodes.count)

        if !leftNodes.isEmpty {
            let leftStart = nodes.count
            nodes[0].left = leftStart
            nodes.append(contentsOf: leftNodes.map { shifted($0, by: leftStart) })
        }
        if !rightNodes.isEmpty {
            let rightStart = nodes.count
            nodes[0].right = rightStart
            nodes.append(contentsOf: rightNodes.map { shifted($0, by: rightStart) })
        }

        return nodes
    }

    private static func shifted(_ node: Node, by offset: Int) -> Node {
        Node(
            point: node.point,
            axis: node.axis,
            left: node.left.map { $0 + offset },
            right: node.right.map { $0 + offset }
        )
    }

    /// Find nearest point to query within threshold distance.
    func nearest(to query: simd_double3) -> (point: simd_double3, distance: Double)? {
        guard !nodes.isEmpty else { return nil }
        return nearestRecursive(nodeIndex: 0, query: query, best: nil)
    }

    private func nearestRecursive(
        nodeIndex: Int,
        query: simd_double3,
        best: (point: simd_double3, distance: Double)?
    ) -> (point: simd_double3, distance: Double)? {
        guard nodeIndex >= 0, nodeIndex < nodes.count else { return best }

        let node = nodes[nodeIndex]
        let dist = simd_distance(query, node.point)

        var currentBest = best
        if currentBest == nil || dist < currentBest!.distance {
            currentBest = (point: node.point, distance: dist)
        }

        let diff = query[node.axis] - node.point[node.axis]
        let nearNode = diff < 0 ? node.left : node.right
        let farNode = diff < 0 ? node.right : node.left

        // Search near side first
        if let nearIdx = nearNode {
            currentBest = nearestRecursive(nodeIndex: nearIdx, query: query, best: currentBest)
        }

        // Check if far side could contain a closer point
        if let farIdx = farNode {
            if currentBest == nil || abs(diff) < currentBest!.distance {
                currentBest = nearestRecursive(nodeIndex: farIdx, query: query, best: currentBest)
            }
        }

        return currentBest
    }
}

// MARK: - Symmetric 3x3 Eigendecomposition

/// Jacobi eigendecomposition for a real symmetric 3x3 matrix. Returns the
/// eigenvalues and a matrix whose columns are the matching orthonormal
/// eigenvectors. The fixed 32 sweeps converge well past double precision for
/// 3x3 matrices and avoid any NaN-producing normalization of zero vectors.
private func symmetricEigen3x3(_ matrix: [[Double]]) -> (values: [Double], vectors: [[Double]]) {
    var a = matrix
    var v: [[Double]] = [
        [1.0, 0.0, 0.0],
        [0.0, 1.0, 0.0],
        [0.0, 0.0, 1.0],
    ]

    for _ in 0..<32 {
        var p = 0
        var q = 1
        var maxOffDiagonal = abs(a[0][1])
        if abs(a[0][2]) > maxOffDiagonal {
            p = 0
            q = 2
            maxOffDiagonal = abs(a[0][2])
        }
        if abs(a[1][2]) > maxOffDiagonal {
            p = 1
            q = 2
            maxOffDiagonal = abs(a[1][2])
        }
        if maxOffDiagonal < 1e-12 { break }

        let app = a[p][p]
        let aqq = a[q][q]
        let apq = a[p][q]
        let theta = (aqq - app) / (2.0 * apq)
        let t: Double
        if theta >= 0 {
            t = 1.0 / (theta + (theta * theta + 1.0).squareRoot())
        } else {
            t = -1.0 / (-theta + (theta * theta + 1.0).squareRoot())
        }
        let c = 1.0 / (t * t + 1.0).squareRoot()
        let s = t * c

        for k in 0..<3 where k != p && k != q {
            let akp = a[k][p]
            let akq = a[k][q]
            a[k][p] = c * akp - s * akq
            a[p][k] = a[k][p]
            a[k][q] = s * akp + c * akq
            a[q][k] = a[k][q]
        }
        a[p][p] = c * c * app - 2.0 * s * c * apq + s * s * aqq
        a[q][q] = s * s * app + 2.0 * s * c * apq + c * c * aqq
        a[p][q] = 0.0
        a[q][p] = 0.0

        for k in 0..<3 {
            let vkp = v[k][p]
            let vkq = v[k][q]
            v[k][p] = c * vkp - s * vkq
            v[k][q] = s * vkp + c * vkq
        }
    }

    return ([a[0][0], a[1][1], a[2][2]], v)
}
