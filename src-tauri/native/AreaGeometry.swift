import CoreGraphics

enum AreaHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var horizontal: CGFloat {
        switch self {
        case .topLeft, .left, .bottomLeft: -1
        case .topRight, .right, .bottomRight: 1
        case .top, .bottom: 0
        }
    }

    var vertical: CGFloat {
        switch self {
        case .topLeft, .top, .topRight: -1
        case .bottomLeft, .bottom, .bottomRight: 1
        case .left, .right: 0
        }
    }

    func point(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.midX + horizontal * rect.width / 2, y: rect.midY + vertical * rect.height / 2)
    }
}

enum AreaGeometry {
    static let minimumSide: CGFloat = 4

    static func isRecordable(_ rect: CGRect) -> Bool {
        rect.width >= minimumSide && rect.height >= minimumSide
    }

    static func defaultSelection(in bounds: CGRect) -> CGRect {
        let selection = bounds.insetBy(dx: bounds.width * 0.2, dy: bounds.height * 0.2)
        return isRecordable(selection) ? selection : bounds
    }

    static func contained(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let size = CGSize(width: min(rect.width, bounds.width), height: min(rect.height, bounds.height))
        return CGRect(x: max(bounds.minX, min(rect.minX, bounds.maxX - size.width)),
                      y: max(bounds.minY, min(rect.minY, bounds.maxY - size.height)),
                      width: size.width, height: size.height)
    }

    static func drawn(from origin: CGPoint, to point: CGPoint, in bounds: CGRect, ratio: CGFloat?, centered: Bool) -> CGRect {
        let dx = min(bounds.maxX, max(bounds.minX, point.x)) - origin.x
        let dy = min(bounds.maxY, max(bounds.minY, point.y)) - origin.y
        var width = abs(dx)
        var height = abs(dy)
        if centered {
            width = 2 * min(width, origin.x - bounds.minX, bounds.maxX - origin.x)
            height = 2 * min(height, origin.y - bounds.minY, bounds.maxY - origin.y)
        }
        if let ratio {
            width = min(width, height * ratio)
            height = width / ratio
        }
        let xOffset = centered ? width / 2 : (dx < 0 ? width : 0)
        let yOffset = centered ? height / 2 : (dy < 0 ? height : 0)
        return CGRect(x: origin.x - xOffset, y: origin.y - yOffset, width: width, height: height)
    }

    static func resized(_ rect: CGRect, by delta: CGVector, from handle: AreaHandle, in bounds: CGRect,
                        ratio: CGFloat?, centered: Bool) -> CGRect {
        let aspect = ratio ?? 1
        let minimumWidth = max(minimumSide, minimumSide * aspect)
        let minimumHeight = max(minimumSide, minimumSide / aspect)
        let x = ResizeAxis(direction: handle.horizontal, low: rect.minX, high: rect.maxX,
                           lowerLimit: bounds.minX, upperLimit: bounds.maxX, offset: delta.dx,
                           minimum: minimumWidth, centered: centered)
        let y = ResizeAxis(direction: handle.vertical, low: rect.minY, high: rect.maxY,
                           lowerLimit: bounds.minY, upperLimit: bounds.maxY, offset: delta.dy,
                           minimum: minimumHeight, centered: centered)
        var width = x.proposed
        var height = y.proposed
        if let ratio {
            let followsWidth = handle.horizontal != 0 && (handle.vertical == 0 || abs(delta.dx) >= abs(delta.dy * ratio))
            let proposed = followsWidth ? width : height * ratio
            let maximum = min(x.capacity, y.capacity * ratio)
            width = min(maximum, max(minimumWidth, proposed))
            height = width / ratio
        } else {
            width = min(x.capacity, max(minimumSide, width))
            height = min(y.capacity, max(minimumSide, height))
        }
        return contained(CGRect(x: x.origin(for: width), y: y.origin(for: height), width: width, height: height), in: bounds)
    }

    private struct ResizeAxis {
        let capacity: CGFloat
        let proposed: CGFloat
        private let pivot: CGFloat
        private let direction: CGFloat

        init(direction: CGFloat, low: CGFloat, high: CGFloat, lowerLimit: CGFloat, upperLimit: CGFloat,
             offset: CGFloat, minimum: CGFloat, centered: Bool) {
            let signedLength = high - low + direction * offset * (centered ? 2 : 1)
            if centered || direction == 0 {
                pivot = (low + high) / 2
                self.direction = 0
                capacity = 2 * min(pivot - lowerLimit, upperLimit - pivot)
                proposed = abs(signedLength)
                return
            }

            // Keep the opposite edge fixed and use the side the dragged edge is on.
            pivot = direction < 0 ? high : low
            let before = pivot - lowerLimit
            let after = upperLimit - pivot
            let oppositeCapacity = direction < 0 ? after : before
            let crossed = signedLength < 0 && oppositeCapacity >= minimum
            self.direction = crossed ? -direction : direction
            capacity = self.direction < 0 ? before : after
            proposed = crossed ? -signedLength : max(0, signedLength)
        }

        func origin(for length: CGFloat) -> CGFloat {
            if direction == 0 { return pivot - length / 2 }
            return direction < 0 ? pivot - length : pivot
        }
    }
}
