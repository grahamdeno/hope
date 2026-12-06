import AVFoundation
import LocalAuthentication
import CoreImage
import SwiftUI
import UIKit
import Observation

/// Intruder photos (his request): one quiet front-camera photo when someone fails Hope's Face ID or
/// passcode lock (`lock`), or uses the decoy journal for a while without drawing the secret pattern
/// (`decoy`). Each has its own switch in Settings > Privacy > Intruder photos, on by default.
///
/// The photo is a single frame from the front camera's video feed: no preview, no shutter, nothing on
/// screen (iOS still shows its green camera dot while the camera runs). It is taken only while Hope is
/// in front and only once camera access has been allowed; Hope never asks for camera access from the
/// lock or the decoy. Photos stay in Application Support/Hope/Intruders with complete file protection:
/// never in the chat, never shown to any model, never written to Photos, never sent anywhere.
enum IntruderReason: String {
    case lock
    case decoy

    var words: String {
        switch self {
        case .lock: "Failed Face ID or passcode"
        case .decoy: "Used the journal without the pattern"
        }
    }
}

@MainActor
@Observable
final class IntruderLog {
    static let shared = IntruderLog()

    static let lockKey = "intruderPhotoLock"
    static let decoyKey = "intruderPhotoDecoy"
    private static let seenKey = "intruderSeenAt"
    /// Seconds of use on the decoy (counted from the first touch) before its photo is taken.
    static let decoySeconds: Double = 25

    struct Entry: Identifiable, Hashable {
        let url: URL
        let date: Date
        let reason: IntruderReason
        var id: URL { url }
    }

    private(set) var entries: [Entry] = []
    private var seenAt: Date

    private init() {
        let stamp = UserDefaults.standard.double(forKey: Self.seenKey)
        seenAt = Date(timeIntervalSince1970: stamp)
        reload()
    }

    /// Both switches are on until he turns one off (same defaults as the Settings toggles).
    static var lockOn: Bool { UserDefaults.standard.object(forKey: lockKey) as? Bool ?? true }
    static var decoyOn: Bool { UserDefaults.standard.object(forKey: decoyKey) as? Bool ?? true }

    static var directory: URL {
        let url = Storage.directory.appending(path: "Intruders", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.complete]
        )
        return url
    }

    /// Photos taken since he last looked, newest first.
    var unseen: [Entry] { entries.filter { $0.date > seenAt } }

    func markSeen() {
        seenAt = entries.first?.date ?? Date()
        UserDefaults.standard.set(seenAt.timeIntervalSince1970, forKey: Self.seenKey)
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: Self.directory, includingPropertiesForKeys: nil)) ?? []
        entries = files.compactMap(Self.entry(for:)).sorted { $0.date > $1.date }
    }

    func add(_ jpeg: Data, reason: IntruderReason, at date: Date = Date()) {
        let millis = Int64(date.timeIntervalSince1970 * 1000)
        let url = Self.directory.appending(path: "intruder-\(millis)-\(reason.rawValue).jpg")
        do {
            try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            return
        }
        reload()
    }

    func delete(_ entry: Entry) {
        try? FileManager.default.removeItem(at: entry.url)
        reload()
    }

    func deleteAll() {
        for entry in entries { try? FileManager.default.removeItem(at: entry.url) }
        reload()
    }

    /// File names are `intruder-<unix millis>-<reason>.jpg`.
    private static func entry(for url: URL) -> Entry? {
        guard url.pathExtension == "jpg" else { return nil }
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-")
        guard parts.count == 3, parts[0] == "intruder", let millis = Int64(parts[1]),
              let reason = IntruderReason(rawValue: String(parts[2])) else { return nil }
        return Entry(url: url, date: Date(timeIntervalSince1970: Double(millis) / 1000), reason: reason)
    }

    // MARK: Triggers

    private var lastCapture: Date = .distantPast

    /// Takes one photo for `reason` when its switch is on and camera access is already allowed.
    /// At most one photo every 10 seconds, so a burst of failures doesn't keep the camera running.
    func capture(_ reason: IntruderReason) {
        let on = reason == .lock ? Self.lockOn : Self.decoyOn
        guard on, AVCaptureDevice.authorizationStatus(for: .video) == .authorized else { return }
        guard Date().timeIntervalSince(lastCapture) > 10 else { return }
        lastCapture = Date()
        // Let any system sheet (Face ID, passcode) finish closing so Hope is fully in front.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard UIApplication.shared.applicationState == .active else { return }
            QuietCamera.shared.snap { data in
                guard let data else { return }
                Task { @MainActor in IntruderLog.shared.add(data, reason: reason) }
            }
        }
    }

    /// A Face ID or passcode failure that counts: a failed match, Cancel or Enter Passcode on the system
    /// sheet, or a lockout. Not the system closing the sheet because Hope went to the background.
    static func countsAsIntruder(_ error: Error?) -> Bool {
        guard let code = (error as? LAError)?.code else { return false }
        switch code {
        case .authenticationFailed, .userCancel, .userFallback, .biometryLockout: return true
        default: return false
        }
    }

    /// Asks for camera access once, only from the unlocked real app, when a switch is on and the
    /// question has never been asked. Never called from the lock or the decoy.
    static func requestAccessIfNeeded() {
        guard lockOn || decoyOn, AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined else { return }
        AVCaptureDevice.requestAccess(for: .video) { _ in }
    }
}

/// One frame from the front camera's video feed: no preview, no photo output, so no shutter sound.
/// Waits about half a second of frames so exposure settles, then stops the camera.
final class QuietCamera: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    static let shared = QuietCamera()

    private let queue = DispatchQueue(label: "com.grahamdeno.hope.intruder-camera")
    private let ciContext = CIContext()
    // Touched only on `queue`.
    private var session: AVCaptureSession?
    private var frames = 0
    private var completion: ((Data?) -> Void)?

    private static let settleFrames = 15

    func snap(_ done: @escaping (Data?) -> Void) {
        queue.async { [self] in
            guard session == nil else { return }
            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                done(nil)
                return
            }
            let s = AVCaptureSession()
            s.beginConfiguration()
            if s.canSetSessionPreset(.high) { s.sessionPreset = .high }
            let output = AVCaptureVideoDataOutput()
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            guard s.canAddInput(input), s.canAddOutput(output) else {
                s.commitConfiguration()
                done(nil)
                return
            }
            s.addInput(input)
            s.addOutput(output)
            if let connection = output.connection(with: .video) {
                if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            }
            s.commitConfiguration()
            session = s
            frames = 0
            completion = done
            s.startRunning()
            // Give up after a few seconds (camera busy or interrupted).
            queue.asyncAfter(deadline: .now() + 4) { [self] in
                if session === s { finish(nil) }
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard completion != nil else { return }
        frames += 1
        guard frames > Self.settleFrames, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: buffer)
        guard let cg = ciContext.createCGImage(image, from: image.extent) else { return finish(nil) }
        finish(UIImage(cgImage: cg).jpegData(compressionQuality: 0.85))
    }

    private func finish(_ data: Data?) {
        let done = completion
        completion = nil
        session?.stopRunning()
        session = nil
        done?(data)
    }
}

// MARK: Views

/// The banner on the unlocked app after someone was photographed: when, and the latest photo.
struct IntruderBanner: View {
    @State private var log = IntruderLog.shared
    @State private var showLog = false

    var body: some View {
        if let latest = log.unseen.first {
            HStack(spacing: 12) {
                IntruderThumb(url: latest.url)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 2) {
                    Text(log.unseen.count == 1 ? "Someone tried to open Hope" : "\(log.unseen.count) tries to open Hope")
                        .font(.subheadline.weight(.semibold))
                    Text("\(latest.date.formatted(date: .abbreviated, time: .shortened)) · \(latest.reason.words)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("View") { showLog = true }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button {
                    log.markSeen()
                } label: {
                    Image(systemName: "xmark").font(.caption.weight(.bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss")
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .padding(.horizontal, 12)
            .sheet(isPresented: $showLog, onDismiss: { log.markSeen() }) {
                NavigationStack { IntruderLogView() }
            }
        }
    }
}

/// Settings > Privacy > Intruder photos: the two switches and the photos.
struct IntruderLogView: View {
    @State private var log = IntruderLog.shared
    @AppStorage(IntruderLog.lockKey) private var lockOn = true
    @AppStorage(IntruderLog.decoyKey) private var decoyOn = true
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var open: IntruderLog.Entry?
    @State private var confirmDeleteAll = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            Section {
                Toggle("After a failed Face ID or passcode", isOn: $lockOn)
                Toggle("After using the decoy journal without the pattern", isOn: $decoyOn)
                switch access {
                case .notDetermined:
                    Button("Allow camera") {
                        AVCaptureDevice.requestAccess(for: .video) { _ in
                            Task { @MainActor in access = AVCaptureDevice.authorizationStatus(for: .video) }
                        }
                    }
                case .denied, .restricted:
                    Button("Camera is off for Hope. Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                default:
                    EmptyView()
                }
            } footer: {
                Text("Hope quietly takes one front-camera photo: no preview and no shutter, but iPhone's green camera dot still shows. The decoy photo is taken after \(Int(IntruderLog.decoySeconds)) seconds of use without the pattern. Photos stay only inside Hope, never in the chat or Photos. You see a notice the next time you open Hope.")
            }
            Section(log.entries.isEmpty ? "No photos" : "Photos") {
                ForEach(log.entries) { entry in
                    Button { open = entry } label: {
                        HStack(spacing: 12) {
                            IntruderThumb(url: entry.url)
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                Text(entry.reason.words).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete { offsets in
                    for i in offsets { log.delete(log.entries[i]) }
                }
                if !log.entries.isEmpty {
                    Button("Delete all", role: .destructive) { confirmDeleteAll = true }
                }
            }
        }
        .navigationTitle("Intruder photos")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            log.reload()
            log.markSeen()
            access = AVCaptureDevice.authorizationStatus(for: .video)
        }
        .confirmationDialog("Delete all intruder photos?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete all", role: .destructive) { log.deleteAll() }
        }
        .fullScreenCover(item: $open) { entry in
            ZStack(alignment: .topTrailing) {
                Color.black.ignoresSafeArea()
                if let image = UIImage(contentsOfFile: entry.url.path) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Button { open = nil } label: {
                    Image(systemName: "xmark.circle.fill").font(.title).symbolRenderingMode(.hierarchical)
                }
                .foregroundStyle(.white)
                .padding()
                .accessibilityLabel("Close")
            }
        }
    }
}

private struct IntruderThumb: View {
    let url: URL
    var body: some View {
        if let image = UIImage(contentsOfFile: url.path) {
            Image(uiImage: image).resizable().scaledToFill()
        } else {
            Color.secondary.opacity(0.2)
        }
    }
}
