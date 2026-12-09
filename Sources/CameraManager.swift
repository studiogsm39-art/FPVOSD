import AVFoundation
import AudioToolbox
import CoreMedia
import CoreVideo
import Photos
import UIKit

enum CameraError: LocalizedError {
    case noCamera, cannotAddInput, cannotAddOutput, notRunning, writerFailed

    var errorDescription: String? {
        switch self {
        case .noCamera: return "Камера недоступна"
        case .cannotAddInput: return "Не удалось подключить камеру"
        case .cannotAddOutput: return "Не удалось подключить запись"
        case .notRunning: return "Камера не запущена"
        case .writerFailed: return "Ошибка записи файла"
        }
    }
}

enum SaveOutcome {
    case savedToPhotos
    case savedToFiles(URL)
    case failed(Error)
}

final class CameraManager: NSObject,
                           AVCaptureVideoDataOutputSampleBufferDelegate,
                           AVCaptureAudioDataOutputSampleBufferDelegate {

    let session = AVCaptureSession()

    /// Рендерер OSD, который «впечатывается» в каждый кадр записи.
    /// Назначается один раз до начала записи.
    var overlay: OSDRenderer?

    /// Все колбэки вызываются на главном потоке.
    var onRecordingStarted: (() -> Void)?
    var onRecordingFinished: ((Result<URL, Error>) -> Void)?

    private let sessionQueue = DispatchQueue(label: "fpv.camera.session")
    private let dataQueue = DispatchQueue(label: "fpv.camera.data", qos: .userInitiated)

    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var hasAudioOutput = false
    private var videoDevice: AVCaptureDevice?
    private var isConfigured = false   // только на sessionQueue

    // MARK: Состояние записи (только на dataQueue)

    private enum RecState { case idle, waitingFirstFrame, recording, finishing }

    private var recState = RecState.idle
    private var pendingURL: URL?
    private var outputURL: URL?
    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var startTime = CMTime.invalid
    private var lastVideoTime = CMTime.invalid
    private let rgbSpace = CGColorSpaceCreateDeviceRGB()

    private static let targetFPS: Int32 = 30
    private static let videoBitrate = 16_000_000

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self,
                           selector: #selector(sessionRuntimeError(_:)),
                           name: .AVCaptureSessionRuntimeError,
                           object: session)
        center.addObserver(self,
                           selector: #selector(sessionInterrupted(_:)),
                           name: .AVCaptureSessionWasInterrupted,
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

        var micAdded = false
        if audio,
           let mic = AVCaptureDevice.default(for: .audio),
           let micInput = try? AVCaptureDeviceInput(device: mic),
           session.canAddInput(micInput) {
            session.addInput(micInput)
            micAdded = true
        }

        // Видео: BGRA-кадры, на которые мы сами накладываем OSD.
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: dataQueue)
        guard session.canAddOutput(videoOutput) else {
            session.commitConfiguration()
            return .failure(CameraError.cannotAddOutput)
        }
        session.addOutput(videoOutput)

        // Звук
        if micAdded {
            audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
            if session.canAddOutput(audioOutput) {
                session.addOutput(audioOutput)
                hasAudioOutput = true
            }
        }

        session.commitConfiguration()

        videoDevice = device
        configureDevice(device)

        if let connection = videoOutput.connection(with: .video) {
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
            // Фиксированные 30 к/с, если формат это поддерживает.
            let fps = Double(CameraManager.targetFPS)
            let supports30 = device.activeFormat.videoSupportedFrameRateRanges.contains {
                $0.minFrameRate <= fps && $0.maxFrameRate >= fps
            }
            if supports30 {
                let duration = CMTime(value: 1, timescale: CameraManager.targetFPS)
                device.activeVideoMinFrameDuration = duration
                device.activeVideoMaxFrameDuration = duration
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

    /// Прерывание (звонок и т.п.): корректно закрываем файл, чтобы он не потерялся.
    @objc private func sessionInterrupted(_ notification: Notification) {
        stopRecording()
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
        if let connection = videoOutput.connection(with: .video) {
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
            guard self.isConfigured, self.session.isRunning else {
                DispatchQueue.main.async { self.onRecordingFinished?(.failure(CameraError.notRunning)) }
                return
            }
            if let connection = self.videoOutput.connection(with: .video) {
                if connection.isVideoOrientationSupported {
                    connection.videoOrientation = .landscapeRight
                }
                self.applyBestStabilization(to: connection)
            }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("FPV_\(CameraManager.timestamp()).mov")
            try? FileManager.default.removeItem(at: url)
            self.dataQueue.async { self.beginRecording(to: url) }
        }
    }

    func stopRecording() {
        dataQueue.async { [weak self] in
            self?.finishRecording()
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        return formatter.string(from: Date())
    }

    // MARK: dataQueue: старт

    private func beginRecording(to url: URL) {
        guard recState == .idle else {
            // Предыдущая запись еще закрывается: сообщаем, чтобы кнопка не осталась заблокированной.
            DispatchQueue.main.async { [weak self] in
                self?.onRecordingFinished?(.failure(CameraError.notRunning))
            }
            return
        }
        pendingURL = url
        recState = .waitingFirstFrame

        // Если кадры не пришли, не зависаем.
        dataQueue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self,
                  self.recState == .waitingFirstFrame,
                  self.pendingURL == url else { return }
            self.pendingURL = nil
            self.recState = .idle
            DispatchQueue.main.async { self.onRecordingFinished?(.failure(CameraError.notRunning)) }
        }
    }

    /// Писатель создается по первому кадру, чтобы взять реальный размер буфера.
    private func setupWriter(url: URL, width: Int, height: Int, startAt pts: CMTime) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)

        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: CameraManager.videoBitrate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(CameraManager.targetFPS),
                AVVideoMaxKeyFrameIntervalKey: Int(CameraManager.targetFPS)
            ] as [String: Any]
        ]
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vIn.expectsMediaDataInRealTime = true

        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height
        ]
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn,
                                                           sourcePixelBufferAttributes: attrs)
        guard writer.canAdd(vIn) else { throw CameraError.writerFailed }
        writer.add(vIn)

        var aIn: AVAssetWriterInput?
        if hasAudioOutput {
            var settings = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov) as? [String: Any]
            if settings == nil {
                settings = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 44100,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 96000
                ]
            }
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            if writer.canAdd(input) {
                writer.add(input)
                aIn = input
            }
        }

        guard writer.startWriting() else { throw writer.error ?? CameraError.writerFailed }
        writer.startSession(atSourceTime: pts)

        self.writer = writer
        self.videoInput = vIn
        self.audioInput = aIn
        self.adaptor = adaptor
        self.outputURL = url
        self.startTime = pts
        self.lastVideoTime = .invalid
    }

    // MARK: dataQueue: кадры

    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }
        if output === videoOutput {
            handleVideo(sampleBuffer)
        } else if output === audioOutput {
            handleAudio(sampleBuffer)
        }
    }

    private func handleVideo(_ sb: CMSampleBuffer) {
        if recState == .waitingFirstFrame {
            guard let url = pendingURL, let pb = CMSampleBufferGetImageBuffer(sb) else { return }
            let pts = CMSampleBufferGetPresentationTimeStamp(sb)
            do {
                try setupWriter(url: url,
                                width: CVPixelBufferGetWidth(pb),
                                height: CVPixelBufferGetHeight(pb),
                                startAt: pts)
            } catch {
                pendingURL = nil
                abortRecording(error)
                return
            }
            pendingURL = nil
            recState = .recording
            overlay?.resetSmoothing()
            DispatchQueue.main.async { [weak self] in self?.onRecordingStarted?() }
        }

        guard recState == .recording,
              let writer = writer,
              let vIn = videoInput,
              let adaptor = adaptor else { return }

        if writer.status == .failed {
            abortRecording(writer.error ?? CameraError.writerFailed)
            return
        }

        guard vIn.isReadyForMoreMediaData,
              let src = CMSampleBufferGetImageBuffer(sb),
              let pool = adaptor.pixelBufferPool else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        if lastVideoTime.isValid && pts <= lastVideoTime { return }

        var created: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &created) == kCVReturnSuccess,
              let dst = created else { return }

        let elapsed = max(0, CMTimeGetSeconds(CMTimeSubtract(pts, startTime)))
        guard composeFrame(from: src, to: dst, elapsed: elapsed) else { return }

        if adaptor.append(dst, withPresentationTime: pts) {
            lastVideoTime = pts
        }
    }

    /// Копирует кадр камеры в буфер писателя и рисует поверх OSD.
    private func composeFrame(from src: CVPixelBuffer, to dst: CVPixelBuffer, elapsed: TimeInterval) -> Bool {
        guard CVPixelBufferGetPixelFormatType(src) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetPixelFormatType(dst) == kCVPixelFormatType_32BGRA else { return false }

        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }

        guard let s = CVPixelBufferGetBaseAddress(src),
              let d = CVPixelBufferGetBaseAddress(dst) else { return false }

        let width = CVPixelBufferGetWidth(dst)
        let height = CVPixelBufferGetHeight(dst)
        let sBytes = CVPixelBufferGetBytesPerRow(src)
        let dBytes = CVPixelBufferGetBytesPerRow(dst)
        let rows = min(CVPixelBufferGetHeight(src), height)

        if sBytes == dBytes {
            memcpy(d, s, rows * dBytes)
        } else {
            let rowBytes = min(sBytes, dBytes)
            for row in 0..<rows {
                memcpy(d + row * dBytes, s + row * sBytes, rowBytes)
            }
        }

        guard let overlay = overlay else { return true }
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(data: d,
                                  width: width,
                                  height: height,
                                  bitsPerComponent: 8,
                                  bytesPerRow: dBytes,
                                  space: rgbSpace,
                                  bitmapInfo: bitmapInfo) else { return true }
        overlay.draw(in: ctx,
                     pixelSize: CGSize(width: width, height: height),
                     elapsed: elapsed)
        return true
    }

    private func handleAudio(_ sb: CMSampleBuffer) {
        guard recState == .recording,
              let writer = writer,
              writer.status == .writing,
              let aIn = audioInput,
              aIn.isReadyForMoreMediaData else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sb)
        guard pts >= startTime else { return }
        aIn.append(sb)
    }

    // MARK: dataQueue: завершение

    private func finishRecording() {
        switch recState {
        case .idle, .finishing:
            return

        case .waitingFirstFrame:
            pendingURL = nil
            recState = .idle
            DispatchQueue.main.async { [weak self] in
                self?.onRecordingFinished?(.failure(CameraError.notRunning))
            }

        case .recording:
            recState = .finishing
            guard let writer = writer else {
                recState = .idle
                return
            }
            let url = outputURL
            videoInput?.markAsFinished()
            audioInput?.markAsFinished()
            if lastVideoTime.isValid {
                writer.endSession(atSourceTime: lastVideoTime)
            }
            writer.finishWriting { [weak self] in
                let status = writer.status
                let error = writer.error
                guard let self = self else { return }
                // Сначала сбрасываем состояние, потом сообщаем наверх,
                // чтобы новая запись сразу после этого колбэка не получила отказ.
                self.dataQueue.async {
                    self.resetWriterState()
                    self.recState = .idle
                    DispatchQueue.main.async {
                        if status == .completed, let url = url {
                            self.onRecordingFinished?(.success(url))
                        } else {
                            self.onRecordingFinished?(.failure(error ?? CameraError.writerFailed))
                        }
                    }
                }
            }
        }
    }

    private func abortRecording(_ error: Error) {
        writer?.cancelWriting()
        if let url = outputURL ?? pendingURL {
            try? FileManager.default.removeItem(at: url)
        }
        resetWriterState()
        recState = .idle
        DispatchQueue.main.async { [weak self] in
            self?.onRecordingFinished?(.failure(error))
        }
    }

    private func resetWriterState() {
        writer = nil
        videoInput = nil
        audioInput = nil
        adaptor = nil
        outputURL = nil
        startTime = .invalid
        lastVideoTime = .invalid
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

