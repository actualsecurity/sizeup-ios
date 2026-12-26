import CoreMotion
import SizeUpKit
import SwiftUI
import VisionKit

/// Which way the camera points, while a photo is being taken.
@MainActor
final class Compass {
    private let motion = CMMotionManager()

    /// `isTrue`: with the phone's position known, from true north; else from magnetic north, close enough to start from.
    func start(isTrue: Bool) {
        guard motion.isDeviceMotionAvailable else { return }
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        motion.startDeviceMotionUpdates(using: isTrue && frames.contains(.xTrueNorthZVertical) ? .xTrueNorthZVertical : .xMagneticNorthZVertical)
    }

    var heading: Double? {
        motion.deviceMotion.flatMap { Heading.camera(m31: $0.attitude.rotationMatrix.m31, m32: $0.attitude.rotationMatrix.m32) }
    }

    func stop() { motion.stopDeviceMotionUpdates() }
}

/// The system's camera. Its picture carries no place; what else it carries is removed before it is kept.
struct Camera: UIViewControllerRepresentable {
    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }
    let done: (Data?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let camera = UIImagePickerController()
        camera.sourceType = .camera
        camera.delegate = context.coordinator
        return camera
    }

    func updateUIViewController(_: UIImagePickerController, context _: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (Data?) -> Void
        init(done: @escaping (Data?) -> Void) { self.done = done }

        func imagePickerController(_: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done((info[.originalImage] as? UIImage)?.jpegData(compressionQuality: 0.95))
        }

        func imagePickerControllerDidCancel(_: UIImagePickerController) { done(nil) }
    }
}

/// Apple's page scanner.
struct Scanner: UIViewControllerRepresentable {
    static var isAvailable: Bool { VNDocumentCameraViewController.isSupported }
    /// The pages as pictures; none when the person gave up.
    let done: ([Data]) -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_: VNDocumentCameraViewController, context _: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
        let done: ([Data]) -> Void
        init(done: @escaping ([Data]) -> Void) { self.done = done }

        @MainActor func documentCameraViewController(_: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            done((0..<scan.pageCount).compactMap { scan.imageOfPage(at: $0).jpegData(compressionQuality: 0.9) })
        }

        @MainActor func documentCameraViewControllerDidCancel(_: VNDocumentCameraViewController) { done([]) }
        @MainActor func documentCameraViewController(_: VNDocumentCameraViewController, didFailWithError _: any Error) { done([]) }
    }
}
