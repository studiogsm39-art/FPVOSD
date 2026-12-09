import AVFoundation
import CoreMedia
import Photos
import UIKit

enum CameraError: LocalizedError {
    case noCamera, cannotAddInput, cannotAddOutput, notRunning

    var errorDescription: String? {
        switch self {
        case .noCamera: return "Камера недоступна"
        case .cannotAddInput: return "Не удалось подключить камеру"
        case .cannotAddOutput: return "Не удалось подключить запись"
        case .notRunning: return "Камера не запущена"
        }
    }
}

enum SaveOutcome {
    case savedToPhotos
    case savedToFiles(URL)
    case failed(Error)
}

final class CameraManager: NSObject, AVCaptureFileOutputRecordingDelegate {

    let session = AVCaptureSession()

    /// Все колбэки вызываются на главном потоке.
    var onRecordingStarted: (() -> Void)?
    var onRecordingFinished: ((Result<URL, Error>) -> Void)?

    private let sessionQueue = DispatchQueue(label: "fpv.camera.session")
    private let movieOutput = AVCaptureMovieFileOutput()
    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false   // только на sessionQueue

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(sessionRuntimeError(_:)),
                                               name: .AVCaptureSessionRuntimeError,
                                               object: session)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Разрешения

    func requestPermissions(completion: @escaping (_ video: Bool, _ audio: Bool) -> Void) {
        requestAccess(for: .video) { [weak self] video in
            guard let self = self, video else {
                DispatchQueue.main.async { completion(false, false) }
                return
            }
            self.requestAccess(for: .audio) { audio in
                DispatchQueue.main.async { completion(true, audio) }
            }
        }
    }

    private func requestAccess(for type: AVMediaType, completion: @escaping (Bool) -> Void) {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized:
            completion(true)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: type, completionHandler: completion)
        default:
            completion(false)
        }
    }

    func requestPhotoAccess(completion: @escaping (Bool) -> Void) {
        let status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        switch status {
        case .authorized, .limited:
            completion(true)
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { newStatus in
                DispatchQueue.main.async {
                    completion(newStatus == .authorized || newStatus == .limited)
                }
            }
        default:
            completion(false)
        }
    }

    // MARK: - Конфигурация

    func configure(withAudio audio: Bool, completion: @escaping (Result<Void, Error>) -> Void) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let result = self.configureSession(withAudio: audio)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func configureSession(withAudio audio: Bool) -> Result<Void, Error> {
        if isConfigured { return .success(()) }

        session.beginConfiguration()
        session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high

        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            session.commitConfiguration()
            return .failure(CameraError.noCamera)
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                return .failure(CameraError.cannotAddInput)
            }
            session.addInput(input)
        } catch {
            session.commitConfiguration()
            return .failure(error)
        }

        if audio,
           let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micInput) {
            session.addInput(micInput)
        }

        guard session.canAddOutput(movieOutput) else {
            session.commitConfiguration()
            return .failure(CameraError.cannotAddOutput)
        }
        session.addOutput(movieOutput)
        session.commitConfiguration()

        videoDevice = device
        configureDevice(device)

        if let connection = movieOutput.connection(with: .video) {
            if connection.isVideoOrientationSupported {
                connection.videoOrientation = .landscapeRight
            }
            applyBestStabilization(to: connection)
        }

        isConfigured = true
        return .success(())
    }

    private func configureDevice(_ device: AVCaptureDevice) {
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            if device.isAutoFocusRangeRestrictionSupported {
                device.autoFocusRangeRestriction = .far      // дорога впереди, а не руль
            }
            if device.isSmoothAutoFocusSupported {
                device.isSmoothAutoFocusEnabled = true
            }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            device.unlockForConfiguration()
        } catch {
            // Не критично: работаем с настройками по умолчанию.
        }
    }

    /// Ставит .cinematic. Если формат его не поддерживает, то мягкий откат.
    func applyBestStabilization(to connection: AVCaptureConnection?) {
        guard let connection = connection, connection.isVideoStabilizationSupported else { return }
        let candidates: [AVCaptureVideoStabilizationMode] = [.cinematic, .cinematicExtended, .standard, .auto]
        let format = videoDevice?.activeFormat
        for mode in candidates {
            if let format = format, !format.isVideoStabilizationModeSupported(mode) { continue }
            connection.preferredVideoStabilizationMode = mode
            return
        }
    }

    /// Вызывать на главном потоке после configure().
    func configurePreviewConnection(_ layer: AVCaptureVideoPreviewLayer) {
        guard let connection = layer.connection else { return }
        if connection.isVideoOrientationSupported {
            connection.videoOrientation = .landscapeRight
        }
        applyBestStabilization(to: connection)
    }

    // MARK: - Сессия

    func startSession(completion: (() -> Void)? = nil) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.isConfigured && !self.session.isRunning {
                self.session.startRunning()
            }
            DispatchQueue.main.async { completion?() }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    @objc private func sessionRuntimeError(_ notification: Notification) {
        guard let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError else { return }
        if error.code == .mediaServicesWereReset {
            sessionQueue.async { [weak self] in
                guard let self = self, !self.session.isRunning else { return }
                self.session.startRunning()
            }
        }
    }

    /// Например: "1080p30 STAB:CINEMATIC"
    func currentSummary() -> String {
        var parts: [String] = []
        if let device = videoDevice {
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let duration = device.activeVideoMinFrameDuration
            var text = "\(dims.height)p"
            if duration.value > 0 && duration.timescale > 0 {
                let fps = Int((Double(duration.timescale) / Double(duration.value)).rounded())
                text += "\(fps)"
            }
            parts.append(text)
        }
        if let connection = movieOutput.connection(with: .video) {
            parts.append("STAB:" + CameraManager.stabilizationName(connection.activeVideoStabilizationMode))
        }
        return parts.joined(separator: " ")
    }

    static func stabilizationName(_ mode: AVCaptureVideoStabilizationMode) -> String {
        switch mode {
        case .off: return "OFF"
        case .standard: return "STD"
        case .cinematic: return "CINEMATIC"
        case .cinematicExtended: return "CINE+"
        case .auto: return "AUTO"
        default: return "?"
        }
    }

    // MARK: - Запись

    func startRecording() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if self.movieOutput.isRecording { return }
            guard self.isConfigured, self.session.isRunning else {
                DispatchQueue.main.async { self.onRecordingFinished?(.failure(CameraError.notRunning)) }
                return
            }
            if let connection = self.movieOutput.connection(with: .video) {
                if connection.isVideoOrientationSupported {
                    connection.videoOrientation = .landscapeRight
                }
                self.applyBestStabilization(to: connection)
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("FPV_\(CameraManager.timestamp()).mov")
            try? FileManager.default.removeItem(at: url)
            self.movieOutput.startRecording(to: url, recordingDelegate: self)
        }
    }

    func stopRecording() {
        sessionQueue.async { [weak self] in
            guard let self = self, self.movieOutput.isRecording else { return }
            self.movieOutput.stopRecording()
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    // MARK: - AVCaptureFileOutputRecordingDelegate

    func fileOutput(_ output: AVCaptureFileOutput,
                    didStartRecordingTo fileURL: URL,
                    from connections: [AVCaptureConnection]) {
        DispatchQueue.main.async { [weak self] in self?.onRecordingStarted?() }
    }

    func fileOutput(_ output: AVCaptureFileOutput,
                    didFinishRecordingTo outputFileURL: URL,
                    from connections: [AVCaptureConnection],
                    error: Error?) {
        var success = true
        if let nsError = error as NSError? {
            // Файл может быть валидным, даже если пришла ошибка (например, прерывание сессии).
            success = (nsError.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) ?? false
        }
        DispatchQueue.main.async { [weak self] in
            if success {
                self?.onRecordingFinished?(.success(outputFileURL))
            } else {
                self?.onRecordingFinished?(.failure(error ?? CameraError.notRunning))
            }
        }
    }

    // MARK: - Сохранение

    func saveToLibrary(_ url: URL, completion: @escaping (SaveOutcome) -> Void) {
        let finish: (SaveOutcome) -> Void = { outcome in
            DispatchQueue.main.async { completion(outcome) }
        }

        let handle: (PHAuthorizationStatus) -> Void = { [weak self] status in
            guard let self = self else { return }
            guard status == .authorized || status == .limited else {
                finish(self.moveToDocuments(url))
                return
            }
            PHPhotoLibrary.shared().performChanges({
                _ = PHAssetCreationRequest.creationRequestForAssetFromVideo(atFileURL: url)
            }, completionHandler: { success, error in
                if success {
                    try? FileManager.default.removeItem(at: url)
                    finish(.savedToPhotos)
                } else {
                    finish(self.moveToDocuments(url))
                }
            })
        }

        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .addOnly, handler: handle)
        } else {
            handle(current)
        }
    }

    /// Запасной вариант: файл остается в приложении, доступен через «Файлы».
    private func moveToDocuments(_ url: URL) -> SaveOutcome {
        do {
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let destination = docs.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: url, to: destination)
            return .savedToFiles(destination)
        } catch {
            return .failed(error)
        }
    }
}
