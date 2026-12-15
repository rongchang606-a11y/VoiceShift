import SwiftUI
import VisionKit
import Vision
import AVFoundation

struct PairSheet: View {
    let accept: (Pairing) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var ready = false
    @State private var hint = "请扫描自己电脑上显示的幻声二维码"

    var body: some View {
        NavigationStack {
            VStack {
                Text(hint).padding()
                if ready {
                    PairScanner(found: { text in
                        guard let result = Pairing(text) else {
                            hint = "不是有效的幻声配对码"
                            return
                        }
                        accept(result)
                        dismiss()
                    }, failed: { hint = "相机不可用，请返回手动输入" })
                }
                Spacer()
            }.navigationTitle("扫描配对").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { dismiss() } }
                .task {
                    guard DataScannerViewController.isSupported,
                          await AVCaptureDevice.requestAccess(for: .video),
                          DataScannerViewController.isAvailable else {
                        hint = "无法使用相机，请返回手动输入"
                        return
                    }
                    ready = true
                }
        }
    }
}

private struct PairScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    let failed: () -> Void

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let owner: PairScanner
        init(_ owner: PairScanner) { self.owner = owner }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let value = code.payloadStringValue {
                    owner.found(value)
                    return
                }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false)
        scanner.delegate = context.coordinator
        Task { @MainActor in
            do { try scanner.startScanning() } catch { failed() }
        }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }
}
