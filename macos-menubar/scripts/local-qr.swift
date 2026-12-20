import Foundation
import CoreImage
import AppKit
import Darwin

guard CommandLine.arguments.count == 2,
      var input = String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) else {
    fputs("Usage: local-qr OUTPUT.png < input\n", stderr)
    exit(1)
}
while input.hasSuffix("\n") || input.hasSuffix("\r") { input.removeLast() }
guard !input.isEmpty,
      let data = input.data(using: .utf8),
      let filter = CIFilter(name: "CIQRCodeGenerator") else {
    fputs("Invalid input\n", stderr)
    exit(1)
}
filter.setValue(data, forKey: "inputMessage")
filter.setValue("L", forKey: "inputCorrectionLevel")
guard let qr = filter.outputImage else {
    fputs("QR generation failed\n", stderr)
    exit(1)
}
let scale: CGFloat = 6
let border: CGFloat = 4 * scale
let scaled = qr.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
let extent = CGRect(x: 0, y: 0, width: scaled.extent.width + border * 2, height: scaled.extent.height + border * 2)
let white = CIImage(color: .white).cropped(to: extent)
let image = scaled.transformed(by: CGAffineTransform(translationX: border, y: border)).composited(over: white)
let context = CIContext(options: nil)
guard let cg = context.createCGImage(image, from: extent),
      let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: context, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]),
      detector.features(in: CIImage(cgImage: cg)).compactMap({ ($0 as? CIQRCodeFeature)?.messageString }).contains(input),
      let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else {
    fputs("QR verification failed\n", stderr)
    exit(1)
}
let path = CommandLine.arguments[1]
let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
guard fd >= 0 else {
    fputs("Cannot create output\n", stderr)
    exit(1)
}
let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
do {
    try handle.write(contentsOf: png)
    try handle.close()
} catch {
    unlink(path)
    fputs("Cannot write output\n", stderr)
    exit(1)
}
