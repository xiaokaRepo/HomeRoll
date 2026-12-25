import UIKit
import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

/// „Fotos“ im Teilen-Menü anderer Apps (WhatsApp, Safari, Dateien …): Bilder und Videos direkt auf den eigenen
/// Server sichern – wie „In Fotos sichern“, nur ohne iCloud. Server und Token kommen aus der App (App-Gruppe).
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        // gleiches Erscheinungsbild wie die App (Einstellungen → Erscheinungsbild); „Automatisch“ = wie das iPhone
        overrideUserInterfaceStyle = switch AppGroup.loadTheme() { case "light": .light; case "dark": .dark; default: .unspecified }
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        })
        addChild(host); host.view.frame = view.bounds; host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view); host.didMove(toParent: self)
        model.providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
            .filter { $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) || $0.hasItemConformingToTypeIdentifier(UTType.movie.identifier) }
    }
}

@MainActor @Observable
final class ShareModel {
    var providers: [NSItemProvider] = []
    var failedProviders: [NSItemProvider] = []
    var done = 0
    var duplicates = 0
    var failed = 0
    var running = false
    var finished = false
    var error: String?
    let access = AppGroup.loadAccess()

    static var missingAuthMessage: String {
        if AppGroup.container == nil {
            return String(localized: "未检测到可用的 App Group 共享容器，请在开发者证书重签时为主 App 和 Share 扩展同时开启相同的 App Group。")
        }
        return String(localized: "Bitte zuerst die Fotos-App öffnen und anmelden.")
    }

    func upload(retryFailedOnly: Bool = false) async {
        guard let access, let base = URL(string: access.server) else {
            error = Self.missingAuthMessage
            return
        }
        let batch = retryFailedOnly ? failedProviders : providers
        guard !batch.isEmpty else { return }
        if !retryFailedOnly {
            done = 0; duplicates = 0; failed = 0
        } else {
            failed = 0
        }
        error = nil
        running = true
        finished = false
        var nextFailed: [NSItemProvider] = []
        var firstError: String?
        let up = Uploader(base: base, token: access.token)
        defer { up.finish() }
        for p in batch {
            guard let (file, name, capturedAt) = await Self.file(from: p) else {
                failed += 1; nextFailed.append(p)
                if firstError == nil { firstError = String(localized: "无法读取所选文件") }
                continue
            }
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            switch await up.upload(file, name: name, created: capturedAt) {
            case .created: done += 1
            case .duplicate: duplicates += 1
            case .failed(let reason):
                failed += 1; nextFailed.append(p)
                if firstError == nil { firstError = reason }
            }
        }
        failedProviders = nextFailed
        error = firstError
        running = false
        finished = true
    }

    /// Datei aus der fremden App holen (Video vor Bild, damit Live-/Bewegtbilder als Video ankommen).
    private static func file(from p: NSItemProvider) async -> (URL, String, Date?)? {
        let type = p.hasItemConformingToTypeIdentifier(UTType.movie.identifier) ? UTType.movie : UTType.image
        let preferred = p.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: type) == true } ?? type.identifier
        return await withCheckedContinuation { cont in
            _ = p.loadFileRepresentation(forTypeIdentifier: preferred) { url, _ in
                guard let url else {
                    // manche Apps liefern nur Daten (z. B. ein Bild aus Safari)
                    p.loadDataRepresentation(forTypeIdentifier: preferred) { d, _ in
                        guard let d else { cont.resume(returning: nil); return }
                        let ext = UTType(preferred)?.preferredFilenameExtension ?? "jpg"
                        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                        let f = dir.appendingPathComponent("geteilt.\(ext)")
                        cont.resume(returning: (try? d.write(to: f)) != nil ? (f, f.lastPathComponent, nil) : nil)
                    }
                    return
                }
                // 复制前先读取源文件创建时间，避免拷贝后丢失原始拍摄时间
                let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
                // die Datei gehört dem System nur während dieses Rückrufs → kopieren
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let f = dir.appendingPathComponent(url.lastPathComponent)
                cont.resume(returning: (try? FileManager.default.copyItem(at: url, to: f)) != nil ? (f, url.lastPathComponent, created) : nil)
            }
        }
    }
}

/// Hochladen wie das Backup der App (POST /assets mit Prüfsumme – doppelte erkennt der Server).
final class Uploader {
    enum Result { case created, duplicate, failed(String?) }
    let base: URL
    let token: String
    private let session: URLSession

    init(base: URL, token: String) {
        self.base = base
        self.token = token
        self.session = URLSession(configuration: .default, delegate: TrustHomeCA(), delegateQueue: nil)
    }

    func finish() {
        session.finishTasksAndInvalidate()
    }

    func upload(_ file: URL, name: String, created: Date?) async -> Result {
        guard let sum = try? sha1(file) else { return .failed(String(localized: "无法读取所选文件")) }
        let createdDate = created ?? ((try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date())
        let iso = ISO8601DateFormatter()
        let fields = ["deviceAssetId": "teilen-\(sum)", "deviceId": "fotos-teilen", "fileCreatedAt": iso.string(from: createdDate),
                      "fileModifiedAt": iso.string(from: Date()), "filename": name]
        let boundary = "fotos-\(UUID().uuidString)"
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: body) }
        FileManager.default.createFile(atPath: body.path, contents: nil)
        guard let out = try? FileHandle(forWritingTo: body), let src = try? FileHandle(forReadingFrom: file) else {
            return .failed(String(localized: "无法读取所选文件"))
        }
        var head = ""
        for (k, v) in fields.sorted(by: { $0.key < $1.key }) { head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(k)\"\r\n\r\n\(v)\r\n" }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        head += "--\(boundary)\r\nContent-Disposition: form-data; name=\"assetData\"; filename=\"\(safeFilename(name))\"\r\nContent-Type: \(mime)\r\n\r\n"
        try? out.write(contentsOf: Data(head.utf8))
        try? src.forEachChunk { try? out.write(contentsOf: $0) }
        try? out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8)); try? out.close(); try? src.close()
        var req = URLRequest(url: base.appendingPathComponent("api/assets"))
        req.httpMethod = "POST"; req.timeoutInterval = 600
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        req.setValue(sum, forHTTPHeaderField: "x-immich-checksum")
        do {
            let (d, resp) = try await session.upload(for: req, fromFile: body)
            guard let h = resp as? HTTPURLResponse else { return .failed(String(localized: "服务器响应异常")) }
            if h.statusCode == 200, String(data: d, encoding: .utf8)?.contains("duplicate") == true { return .duplicate }
            if (200..<300).contains(h.statusCode) { return .created }
            if h.statusCode == 401 || h.statusCode == 403 { return .failed(String(localized: "登录已过期，请重新打开主 App 登录")) }
            return .failed(String(localized: "上传失败（HTTP \(h.statusCode)）"))
        } catch let err as URLError {
            switch err.code {
            case .notConnectedToInternet, .networkConnectionLost: return .failed(String(localized: "网络未连接"))
            case .timedOut: return .failed(String(localized: "上传超时"))
            default: return .failed(err.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private func sha1(_ url: URL) throws -> String {
        var h = Insecure.SHA1()
        let f = try FileHandle(forReadingFrom: url)
        try f.forEachChunk { h.update(data: $0) }
        try f.close()
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Heimnetz-Zertifikat (wie in der App) als zusätzlicher Anker.
final class TrustHomeCA: NSObject, URLSessionDelegate {
    private let anchor: SecCertificate? = {
        guard let url = Bundle.main.url(forResource: "HeimnetzCA", withExtension: "der"), let d = try? Data(contentsOf: url) else { return nil }
        return SecCertificateCreateWithData(nil, d as CFData)
    }()
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return (.performDefaultHandling, nil) }
        if SecTrustEvaluateWithError(trust, nil) { return (.useCredential, URLCredential(trust: trust)) }
        if let anchor {
            SecTrustSetAnchorCertificates(trust, [anchor] as CFArray); SecTrustSetAnchorCertificatesOnly(trust, false)
            if SecTrustEvaluateWithError(trust, nil) { return (.useCredential, URLCredential(trust: trust)) }
        }
        return (.cancelAuthenticationChallenge, nil)
    }
}

struct ShareView: View {
    let model: ShareModel
    let close: () -> Void
    private var statusIcon: String {
        if model.finished {
            if model.failed > 0 { return model.done > 0 || model.duplicates > 0 ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill" }
            return "checkmark.circle.fill"
        }
        return model.providers.isEmpty ? "photo.on.rectangle" : "photo.badge.arrow.down"
    }
    private var statusColor: Color {
        if model.finished {
            if model.failed > 0 { return model.done > 0 || model.duplicates > 0 ? .orange : .red }
            return .green
        }
        return model.providers.isEmpty ? .secondary : .blue
    }
    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: statusIcon)
                    .font(.system(size: 54)).foregroundStyle(statusColor).padding(.top, 30)
                Text(title).font(.title3.bold()).multilineTextAlignment(.center)
                if model.running {
                    ProgressView(value: Double(model.done + model.duplicates + model.failed), total: Double(max(1, model.providers.count)))
                        .padding(.horizontal, 40)
                }
                if let e = model.error { Text(e).foregroundStyle(.orange).multilineTextAlignment(.center) }
                Spacer()
                if model.finished {
                    VStack(spacing: 10) {
                        if model.failed > 0 {
                            Button { Task { await model.upload(retryFailedOnly: true) } } label: {
                                Label(String(localized: "重试失败项"), systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered).controlSize(.large)
                        }
                        Button(String(localized: "Fertig"), action: close)
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                } else {
                    Button { Task { await model.upload() } } label: {
                        Label(String(localized: "Auf deinem Server sichern"), systemImage: "arrow.up.circle.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(model.running || model.providers.isEmpty || model.access == nil)
                }
            }
            .padding(24)
            .navigationTitle(String(localized: "Fotos")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Abbrechen"), action: close).disabled(model.running) } }
        }
        .onAppear {
            if model.access == nil {
                model.error = ShareModel.missingAuthMessage
            }
        }
    }
    private var title: String {
        let n = model.providers.count
        if model.finished {
            var parts = [String(localized: "\(model.done) gesichert")]
            if model.duplicates > 0 { parts.append(String(localized: "\(model.duplicates) waren schon da")) }
            if model.failed > 0 { parts.append(String(localized: "\(model.failed) fehlgeschlagen")) }
            return parts.joined(separator: " · ")
        }
        if n == 0 { return String(localized: "没有可上传的图片或视频") }
        return n == 1 ? String(localized: "1 Objekt auf deinen Server sichern") : String(localized: "\(n) Objekte auf deinen Server sichern")
    }
}
