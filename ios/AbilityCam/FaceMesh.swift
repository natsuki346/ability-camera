import AVFoundation
import MediaPipeTasksVision
import SwiftUI

/// 画面に重ねる顔の網目。点の座標は記録しない
struct FaceMesh {
    let points: [CGPoint]           // 0〜1（解析した画像の中での位置）
    let imageSize: CGSize
    let values: [Metric: Double]    // 表情の数値（0〜1）。線の濃さに使う

    /// 実画像の縦横比を保ち、顔の輪郭を模型の顔領域へ収める。模型内の全描画で共通利用する。
    func modelPoints(in bounds: CGRect) -> [CGPoint]? {
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }
        let ovalIndices = Set(MeshTopology.faceOval.flatMap { [$0.0, $0.1] }).filter { $0 < points.count }
        let oval = ovalIndices.map { points[$0] }
        guard let minX = oval.map(\.x).min(), let maxX = oval.map(\.x).max(),
              let minY = oval.map(\.y).min(), let maxY = oval.map(\.y).max(), maxX > minX, maxY > minY else { return nil }
        let sourceWidth = (maxX - minX) * imageSize.width
        let sourceHeight = (maxY - minY) * imageSize.height
        guard sourceWidth > 0, sourceHeight > 0 else { return nil }
        let target = CGRect(x: bounds.minX + bounds.width * 0.18, y: bounds.minY + bounds.height * 0.09,
                            width: bounds.width * 0.64, height: bounds.height * 0.82)
        let scale = min(target.width / sourceWidth, target.height / sourceHeight)
        let fittedWidth = sourceWidth * scale
        let fittedHeight = sourceHeight * scale
        let fittedRect = CGRect(x: target.midX - fittedWidth / 2, y: target.midY - fittedHeight / 2,
                                width: fittedWidth, height: fittedHeight)
        return points.map { point in
            CGPoint(x: fittedRect.minX + (point.x - minX) * imageSize.width * scale,
                    y: fittedRect.minY + (point.y - minY) * imageSize.height * scale)
        }
    }
}

/// MediaPipe が用意している点のつなぎ方
enum MeshTopology {
    typealias Pairs = [(Int, Int)]

    static let tesselation = pairs(FaceLandmarker.tesselationConnections())
    static let faceOval = pairs(FaceLandmarker.faceOvalConnections())
    static let leftEyebrow = pairs(FaceLandmarker.leftEyebrowConnections())
    static let rightEyebrow = pairs(FaceLandmarker.rightEyebrowConnections())
    static let eyebrows = leftEyebrow + rightEyebrow
    static let leftEye = pairs(FaceLandmarker.leftEyeConnections())
    static let rightEye = pairs(FaceLandmarker.rightEyeConnections())
    static let eyes = leftEye + rightEye
    static let sketchTessellation: Pairs = tesselation.enumerated().filter { $0.offset.isMultiple(of: 8) }.map { $0.element }
    static let browRepresentativeLandmarks: Set<Int> = [52, 65, 282, 295]
    static let eyeRepresentativeLandmarks: Set<Int> = [159, 145, 386, 374]
    static let lipRepresentativeLandmarks: Set<Int> = [13, 14, 61, 291]
    static let noseLandmarks: Set<Int> = [1, 4, 5, 6]
    /// 唇の外側（口角を上げる）と内側（口を開ける）に分ける
    static let lipsOuter = pairs(FaceLandmarker.lipsConnections()).filter { !innerLip.contains($0.0) || !innerLip.contains($0.1) }
    static let lipsInner = pairs(FaceLandmarker.lipsConnections()).filter { innerLip.contains($0.0) && innerLip.contains($0.1) }

    private static let innerLip: Set<Int> = [78, 191, 80, 81, 82, 13, 312, 311, 310, 415, 308,
                                             95, 88, 178, 87, 14, 317, 402, 318, 324]

    static let leftEyebrowLandmarks = Set(leftEyebrow.flatMap { [$0.0, $0.1] })
    static let rightEyebrowLandmarks = Set(rightEyebrow.flatMap { [$0.0, $0.1] })
    static let leftEyeLandmarks = Set(leftEye.flatMap { [$0.0, $0.1] })
    static let rightEyeLandmarks = Set(rightEye.flatMap { [$0.0, $0.1] })
    static let outerLipLandmarks = Set(lipsOuter.flatMap { [$0.0, $0.1] })
    static let innerLipLandmarks = Set(lipsInner.flatMap { [$0.0, $0.1] })
    static let faceOvalLandmarks = Set(faceOval.flatMap { [$0.0, $0.1] })
    static let modelLandmarkIndices = faceOvalLandmarks
        .union(leftEyebrowLandmarks).union(rightEyebrowLandmarks)
        .union(leftEyeLandmarks).union(rightEyeLandmarks)
        .union(outerLipLandmarks).union(innerLipLandmarks)
        .union(noseLandmarks).union(browRepresentativeLandmarks)
        .union(eyeRepresentativeLandmarks).union(lipRepresentativeLandmarks)

    static func representativeLandmarks(for regions: Set<FaceRegion>) -> Set<Int> {
        (regions.contains(.brows) ? browRepresentativeLandmarks : [])
            .union(regions.contains(.eyes) ? eyeRepresentativeLandmarks : [])
            .union(regions.contains(.mouth) ? lipRepresentativeLandmarks : [])
            .union(regions.contains(.nose) ? noseLandmarks : [])
    }

    private static func pairs(_ c: [Connection]) -> Pairs { c.map { (Int($0.start), Int($0.end)) } }
}

enum FaceChangeMarker {
    /// Uses the existing detection start and data-meter display cap; this only colors a marker.
    static func color(z: Double) -> Color {
        let t = min(1, max(0, (abs(z) - DiffCriteria.startZ) / (MeterTrack.zMax - DiffCriteria.startZ)))
        let stops: [(Double, (Double, Double, Double))] = [
            (0, (0.18, 0.68, 0.34)), (1.0 / 3, (0.94, 0.83, 0.20)),
            (2.0 / 3, (0.98, 0.48, 0.12)), (1, (0.86, 0.16, 0.17))
        ]
        let segment = min(2, max(0, Int(t * 3)))
        let (start, a) = stops[segment], (end, b) = stops[segment + 1]
        let f = (t - start) / (end - start)
        return Color(red: a.0 + (b.0 - a.0) * f,
                     green: a.1 + (b.1 - a.1) * f,
                     blue: a.2 + (b.2 - a.2) * f)
    }
}

struct MeshOverlay: View {
    let mesh: FaceMesh
    var fill = false    // プレビューが resizeAspectFill のとき
    var highlightStrengths: [FaceRegion: Double] = [:]

    var body: some View {
        Canvas { ctx, size in
            guard mesh.imageSize.width > 0 else { return }
            // プレビューと同じ置き方（resizeAspect は余白を除いた領域、resizeAspectFill ははみ出す領域）。前面カメラでは呼び出し元が表示鏡に合わせて網目も反転する。
            let k = fill ? max(size.width / mesh.imageSize.width, size.height / mesh.imageSize.height)
                         : min(size.width / mesh.imageSize.width, size.height / mesh.imageSize.height)
            let w = mesh.imageSize.width * k, h = mesh.imageSize.height * k
            let r = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
            let pts = mesh.points.map { CGPoint(x: r.minX + $0.x * r.width, y: r.minY + $0.y * r.height) }

            func path(_ c: MeshTopology.Pairs) -> Path {
                var p = Path()
                for (a, b) in c where a < pts.count && b < pts.count {
                    p.move(to: pts[a]); p.addLine(to: pts[b])
                }
                return p
            }
            ctx.stroke(path(MeshTopology.sketchTessellation), with: .color(Color.white.opacity(0.44)), lineWidth: 0.6)
            ctx.stroke(path(MeshTopology.faceOval), with: .color(Color.white.opacity(0.70)), lineWidth: 0.8)
            ctx.stroke(path(MeshTopology.eyebrows), with: .color(Color.white.opacity(0.95)), lineWidth: 1.0)
            ctx.stroke(path(MeshTopology.eyes), with: .color(Color.white.opacity(0.95)), lineWidth: 1.0)
            ctx.stroke(path(MeshTopology.lipsOuter + MeshTopology.lipsInner), with: .color(Color.white.opacity(0.96)), lineWidth: 1.0)
            var activeByIndex: [Int: Double] = [:]
            for (region, z) in highlightStrengths {
                for index in MeshTopology.representativeLandmarks(for: [region]) {
                    activeByIndex[index] = max(activeByIndex[index] ?? 0, abs(z))
                }
            }
            let representativePoints = MeshTopology.representativeLandmarks(for: Set(FaceRegion.allCases))
            for index in representativePoints where index < pts.count {
                let point = pts[index]
                let radius: CGFloat = activeByIndex[index] == nil ? 2.2 : 3.2
                let marker = CGRect(x: point.x - radius, y: point.y - radius,
                                    width: radius * 2, height: radius * 2)
                if let z = activeByIndex[index] {
                    ctx.stroke(Path(ellipseIn: marker), with: .color(.white), lineWidth: 1.2)
                    let centerRadius = radius * 0.64
                    ctx.fill(Path(ellipseIn: CGRect(x: point.x - centerRadius, y: point.y - centerRadius,
                                                    width: centerRadius * 2, height: centerRadius * 2)), with: .color(FaceChangeMarker.color(z: z)))
                } else {
                    ctx.fill(Path(ellipseIn: marker), with: .color(.white.opacity(0.55)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}
