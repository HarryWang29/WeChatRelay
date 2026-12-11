import AppKit
import Foundation
import WebKit

final class PDFRenderer: NSObject, WKNavigationDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?
    private var completion: ((Result<URL, Error>) -> Void)?
    private var outputURL: URL?
    private var timeoutTimer: Timer?

    // Keep active renderers alive until finished
    private static var activeRenderers: [PDFRenderer] = []

    static func render(htmlURL: URL, outputPDFURL: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        DispatchQueue.main.async {
            let renderer = PDFRenderer()
            activeRenderers.append(renderer)
            renderer.start(htmlURL: htmlURL, outputPDFURL: outputPDFURL) { result in
                completion(result)
                activeRenderers.removeAll { $0 === renderer }
            }
        }
    }

    private func start(htmlURL: URL, outputPDFURL: URL, completion: @escaping (Result<URL, Error>) -> Void) {
        self.outputURL = outputPDFURL
        self.completion = completion

        // A4 width at 72 dpi is 595.28pt
        let frame = NSRect(x: -10000, y: -10000, width: 595, height: 842)
        let win = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false

        let config = WKWebViewConfiguration()
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 595, height: 842), configuration: config)
        wv.navigationDelegate = self
        win.contentView = wv

        self.window = win
        self.webView = wv

        // Safety fallback if NSPrintOperation ever stalls
        self.timeoutTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
            guard let self, let wv = self.webView, let out = self.outputURL else { return }
            self.fallbackCreatePDF(webView: wv, outputURL: out)
        }

        let readAccessDir = htmlURL.deletingLastPathComponent()
        wv.loadFileURL(htmlURL, allowingReadAccessTo: readAccessDir)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Properly await all local images decoding via callAsyncJavaScript
        let waitImagesBody = """
        await Promise.all(Array.from(document.images).map(img => {
            if (img.complete && img.naturalWidth > 0) return Promise.resolve();
            return new Promise(res => {
                img.onload = res;
                img.onerror = res;
                setTimeout(res, 3000);
            });
        }));
        return true;
        """
        webView.callAsyncJavaScript(waitImagesBody, arguments: [:], in: nil, in: .page) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self?.printToPDF()
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    private func printToPDF() {
        guard let webView, let outputURL else {
            finish(.failure(NSError(domain: "PDFRenderer", code: 1)))
            return
        }

        let printInfo = NSPrintInfo.shared.copy() as! NSPrintInfo
        printInfo.paperSize = NSSize(width: 595.28, height: 841.89) // A4
        printInfo.topMargin = 36
        printInfo.bottomMargin = 36
        printInfo.leftMargin = 32
        printInfo.rightMargin = 32
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .automatic
        printInfo.isHorizontallyCentered = true
        printInfo.isVerticallyCentered = false
        printInfo.jobDisposition = .save
        printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = outputURL

        let printOp = webView.printOperation(with: printInfo)
        printOp.showsPrintPanel = false
        printOp.showsProgressPanel = false

        if let win = self.window {
            printOp.runModal(
                for: win,
                delegate: self,
                didRun: #selector(printOperationDidRun(_:success:contextInfo:)),
                contextInfo: nil
            )
        } else {
            let ok = printOp.run()
            if ok && FileManager.default.fileExists(atPath: outputURL.path) {
                finish(.success(outputURL))
            } else {
                fallbackCreatePDF(webView: webView, outputURL: outputURL)
            }
        }
    }

    @objc private func printOperationDidRun(
        _ printOperation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        guard let outputURL else { return }
        if success && FileManager.default.fileExists(atPath: outputURL.path) {
            finish(.success(outputURL))
        } else if let webView {
            fallbackCreatePDF(webView: webView, outputURL: outputURL)
        } else {
            finish(.failure(NSError(domain: "PDFRenderer", code: 2)))
        }
    }

    private func fallbackCreatePDF(webView: WKWebView, outputURL: URL) {
        let cfg = WKPDFConfiguration()
        webView.createPDF(configuration: cfg) { [weak self] result in
            switch result {
            case .success(let data):
                do {
                    try data.write(to: outputURL)
                    self?.finish(.success(outputURL))
                } catch {
                    self?.finish(.failure(error))
                }
            case .failure(let err):
                self?.finish(.failure(err))
            }
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        guard let cb = completion else { return }
        completion = nil
        timeoutTimer?.invalidate()
        timeoutTimer = nil
        let wv = webView
        let win = window
        webView?.navigationDelegate = nil
        webView = nil
        window = nil
        cb(result)
        // Defer closing the offscreen window until NSPrintOperation finishes its modal teardown
        DispatchQueue.main.async {
            wv?.removeFromSuperview()
            win?.orderOut(nil)
            win?.close()
        }
    }
}
