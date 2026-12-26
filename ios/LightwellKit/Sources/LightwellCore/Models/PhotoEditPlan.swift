import Foundation

/// Turns what the editor shows (rotate, then mirror, with a centred crop frame on top) into the list Immich accepts:
/// the crop comes first and is measured on the untouched, upright photo.
public struct PhotoEditPlan: Sendable, Equatable {
    public var rotation: Int
    public var mirroredHorizontal: Bool
    public var mirroredVertical: Bool
    /// Width / height of the crop frame as the user sees it, `nil` for no crop.
    public var cropRatio: Double?

    public init(
        rotation: Int = 0,
        mirroredHorizontal: Bool = false,
        mirroredVertical: Bool = false,
        cropRatio: Double? = nil
    ) {
        self.rotation = rotation
        self.mirroredHorizontal = mirroredHorizontal
        self.mirroredVertical = mirroredVertical
        self.cropRatio = cropRatio
    }

    public var isSideways: Bool { rotation % 180 != 0 }

    public func actions(originalWidth: Int, originalHeight: Int) -> [AssetEditActionItem] {
        var actions: [AssetEditActionItem] = []
        if let cropRatio, cropRatio > 0, originalWidth > 0, originalHeight > 0 {
            let ratio = isSideways ? 1 / cropRatio : cropRatio
            let width = min(originalWidth, max(1, Int((Double(originalHeight) * ratio).rounded())))
            let height = min(originalHeight, max(1, Int((Double(originalWidth) / ratio).rounded())))
            actions.append(.crop(CropParameters(
                x: (originalWidth - width) / 2,
                y: (originalHeight - height) / 2,
                width: width,
                height: height
            )))
        }
        if rotation != 0 { actions.append(.rotate(RotateParameters(angle: rotation))) }
        if mirroredHorizontal { actions.append(.mirror(MirrorParameters(axis: .horizontal))) }
        if mirroredVertical { actions.append(.mirror(MirrorParameters(axis: .vertical))) }
        return actions
    }
}
