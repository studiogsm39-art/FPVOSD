import UIKit
import AVFoundation

final class PreviewView: UIView {
    override class var layerClass: AnyClass { return AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { return layer as! AVCaptureVideoPreviewLayer }
}

final class FlightViewController: UIViewController {

    private let previewView = PreviewView()
    private let osd = OSDView()
    private let camera = CameraManager()
    private let telemetry = TelemetryManager()

    private var bootstrapped = false
    private var cameraReady = false
    private var isRecording = false
    private var cleanMode = false
    private var peeking = false
    private var peekWorkItem: DispatchWorkItem?
    private var recordTimer: Timer?
    private var recordStartDate: Date?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    // MARK: Ориентация / системные элементы

    override var prefersStatusBarHidden: Bool { return true }
    override var prefersHomeIndicatorAutoHidden: Bool { return true }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { return .landscapeRight }
    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation { return .landscapeRight }
    override var shouldAutorotate: Bool { return true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { return .bottom }

    // MARK: Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black

        // Превью и OSD занимают одну и ту же рамку 16:9 (как кадр записи),
        // поэтому на экране видно ровно то, что попадает в файл.
        previewView.previewLayer.session = camera.session
        previewView.previewLayer.videoGravity = .resizeAspect
        previewView.frame = videoRect()
        view.addSubview(previewView)

        osd.frame = videoRect()
        view.addSubview(osd)

        camera.overlay = osd.videoOverlay

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleScreenTap))
        tap.cancelsTouchesInView = false
        view.addGestureRecognizer(tap)

        bindCallbacks()
        osd.updateTelemetry(telemetry.status)
        osd.setRecording(false, elapsed: 0)

        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isBatteryMonitoringEnabled = true

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appDidEnterBackground),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(screenCaptureChanged),
                           name: UIScreen.capturedDidChangeNotification, object: nil)

        bootstrap()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let rect = videoRect()
        previewView.frame = rect
        osd.frame = rect
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        recordTimer?.invalidate()
    }

    /// Рамка кадра 16:9, вписанная в экран по центру.
    private func videoRect() -> CGRect {
        let bounds = view.bounds
        let aspect: CGFloat = 16.0 / 9.0
        var w = bounds.width
        var h = w / aspect
        if h > bounds.height {
            h = bounds.height
            w = h * aspect
        }
        return CGRect(x: (bounds.width - w) / 2,
                      y: (bounds.height - h) / 2,
                      width: w,
                      height: h)
    }

    // MARK: Привязка колбэков

    private func bindCallbacks() {
        telemetry.onAttitude = { [weak self] roll, pitch in
            self?.osd.updateAttitude(roll: roll, pitchDeg: pitch)
        }
        telemetry.onStatus = { [weak self] status in
            self?.osd.updateTelemetry(status)
        }

        camera.onRecordingStarted = { [weak self] in self?.handleRecordingStarted() }
        camera.onRecordingFinished = { [weak self] result in self?.handleRecordingFinished(result) }

        osd.onRecordTap = { [weak self] in self?.toggleRecording() }
        osd.onHideTap = { [weak self] in
            guard let self = self else { return }
            self.setCleanMode(!self.cleanMode)
        }
        osd.onColorTap = { [weak self] in
            guard let self = self else { return }
            if self.isRecording || self.cleanMode { self.peek(for: 3) }
        }
        osd.onAltitudeReset = { [weak self] in
            self?.telemetry.zeroAltitude()
            self?.osd.showMessage("ВЫСОТА ОБНУЛЕНА")
        }
    }

    // MARK: Запуск: разрешения -> камера -> датчики

    private func bootstrap() {
        camera.requestPermissions { [weak self] videoOK, audioOK in
            guard let self = self else { return }

            guard videoOK else {
                self.osd.showMessage("НЕТ ДОСТУПА К КАМЕРЕ. РАЗРЕШИТЕ В НАСТРОЙКАХ", duration: 6)
                self.requestPhotoThenStartTelemetry()
                return
            }

            self.camera.configure(withAudio: audioOK) { result in
                switch result {
                case .success:
                    self.camera.configurePreviewConnection(self.previewView.previewLayer)
                    self.camera.startSession {
                        self.cameraReady = true
                        self.osd.setInfo(self.camera.currentSummary())
                        self.osd.showMessage(audioOK ? "СТАБИЛИЗАЦИЯ: " + self.stabilizationLabel()
                                                     : "МИКРОФОН ВЫКЛЮЧЕН: ВИДЕО БУДЕТ БЕЗ ЗВУКА", duration: 3)
                    }
                case .failure(let error):
                    self.osd.showMessage("КАМЕРА: " + error.localizedDescription.uppercased(), duration: 5)
                }
                self.requestPhotoThenStartTelemetry()
            }
        }
    }

    private func stabilizationLabel() -> String {
        let summary = camera.currentSummary()
        if let range = summary.range(of: "STAB:") {
            return String(summary[range.upperBound...])
        }
        return "?"
    }

    private func requestPhotoThenStartTelemetry() {
        camera.requestPhotoAccess { [weak self] _ in
            guard let self = self else { return }
            self.bootstrapped = true
            self.telemetry.start()
        }
    }

    // MARK: Жизненный цикл приложения

    @objc private func appDidEnterBackground() {
        if isRecording {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "finishRecording") { [weak self] in
                self?.endBackgroundTask()
            }
            camera.stopRecording()
        }
        telemetry.stop()
    }

    @objc private func appDidBecomeActive() {
        guard bootstrapped else { return }
        telemetry.start()
        camera.startSession()
        screenCaptureChanged()
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    // MARK: Запись

    private func toggleRecording() {
        guard cameraReady else {
            osd.showMessage("КАМЕРА НЕ ГОТОВА")
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        osd.setRecordEnabled(false)       // до ответа камеры
        if isRecording {
            camera.stopRecording()
        } else {
            camera.startRecording()
        }
    }

    private func handleRecordingStarted() {
        isRecording = true
        recordStartDate = Date()
        osd.setRecordEnabled(true)
        osd.setRecording(true, elapsed: 0)

        recordTimer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, let start = self.recordStartDate else { return }
            self.osd.setRecording(true, elapsed: Date().timeIntervalSince(start))
        }
        RunLoop.main.add(timer, forMode: .common)
        recordTimer = timer

        // Подтверждение старта: кнопки на секунду видны, затем интерфейс очищается.
        peek(for: 1.2)
    }

    private func handleRecordingFinished(_ result: Result<URL, Error>) {
        isRecording = false
        recordTimer?.invalidate()
        recordTimer = nil
        recordStartDate = nil
        osd.setRecordEnabled(true)
        osd.setRecording(false, elapsed: 0)
        peekWorkItem?.cancel()
        peeking = false
        updateControls()

        switch result {
        case .success(let url):
            osd.showMessage("СОХРАНЕНИЕ ВИДЕО...", duration: 10)
            camera.saveToLibrary(url) { [weak self] outcome in
                guard let self = self else { return }
                switch outcome {
                case .savedToPhotos:
                    self.osd.showMessage("ВИДЕО С OSD СОХРАНЕНО В ФОТО")
                case .savedToFiles:
                    self.osd.showMessage("НЕТ ДОСТУПА К ФОТО. ВИДЕО В «ФАЙЛАХ» → FPV OSD", duration: 6)
                case .failed(let error):
                    self.osd.showMessage("ОШИБКА СОХРАНЕНИЯ: " + error.localizedDescription.uppercased(), duration: 6)
                }
                self.endBackgroundTask()
            }
        case .failure(let error):
            osd.showMessage("ОШИБКА ЗАПИСИ: " + error.localizedDescription.uppercased(), duration: 5)
            endBackgroundTask()
        }
    }

    // MARK: Чистый интерфейс

    private func setCleanMode(_ on: Bool) {
        guard cleanMode != on else { return }
        cleanMode = on
        osd.setCleanMode(on)
        if on {
            peekWorkItem?.cancel()
            peeking = false
        }
        updateControls()
    }

    @objc private func screenCaptureChanged() {
        // Включена системная запись экрана: автоматически прячем кнопки.
        if UIScreen.main.isCaptured && !cleanMode {
            setCleanMode(true)
        }
    }

    private func updateControls() {
        let hidden = (isRecording || cleanMode) && !peeking
        osd.setControlsHidden(hidden, animated: true)
    }

    @objc private func handleScreenTap() {
        guard isRecording || cleanMode else { return }
        peek(for: 3)
    }

    /// Временно показывает кнопки, потом снова прячет.
    private func peek(for seconds: TimeInterval) {
        peeking = true
        updateControls()
        peekWorkItem?.cancel()

        let item = DispatchWorkItem { [weak self] in
            self?.peeking = false
            self?.updateControls()
        }
        peekWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }
}
