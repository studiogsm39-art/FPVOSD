import Foundation
import CoreMotion
import CoreLocation
import UIKit

enum GPSStatus { case denied, searching, locked }
enum AltitudeSource { case none, barometer, gps }

struct TelemetryStatus: Equatable {
    var speedKmh: Double? = nil            // nil = нет данных (на экране "--")
    var altitude: Double? = nil            // метры относительно старта
    var altitudeSource: AltitudeSource = .none
    var gps: GPSStatus = .searching
    var gpsBars: Int = 0                   // 0...4
    var batteryLevel: Float? = nil         // 0...1
    var isCharging: Bool = false
}

final class TelemetryManager: NSObject, CLLocationManagerDelegate {

    /// roll в радианах (+ = по часовой), pitch в градусах (+ = камера вверх). Частота 60 Гц, главный поток.
    var onAttitude: ((_ rollRadians: Double, _ pitchDegrees: Double) -> Void)?
    var onStatus: ((TelemetryStatus) -> Void)?

    private(set) var status = TelemetryStatus() {
        didSet { if status != oldValue { onStatus?(status) } }
    }

    private let motionManager = CMMotionManager()
    private let altimeter = CMAltimeter()
    private let locationManager = CLLocationManager()
    private var watchdog: Timer?
    private var isRunning = false

    // Фильтр вектора гравитации
    private var gx = -1.0, gy = 0.0, gz = 0.0
    private var hasGravity = false
    private let filterAlpha = 0.6

    // Высота
    private var barometerActive = false
    private var baroAltitude: Double?
    private var gpsBaseAltitude: Double?
    private var gpsAltitude: Double?

    // GPS
    private var authDenied = false
    private var lastLocationDate: Date?

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.activityType = .otherNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    // MARK: - Жизненный цикл

    func start() {
        guard !isRunning else { return }
        isRunning = true
        UIDevice.current.isBatteryMonitoringEnabled = true
        startMotion()
        startAltimeter()
        handleAuthorization(locationManager.authorizationStatus)

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
        tick()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        motionManager.stopDeviceMotionUpdates()
        altimeter.stopRelativeAltitudeUpdates()
        locationManager.stopUpdatingLocation()
        watchdog?.invalidate()
        watchdog = nil
        hasGravity = false
    }

    /// Обнуляет высоту: «ноль» = текущее положение.
    func zeroAltitude() {
        gpsBaseAltitude = nil
        gpsAltitude = nil
        if barometerActive {
            altimeter.stopRelativeAltitudeUpdates()
            baroAltitude = 0
            startAltimeter()
        }
        publishAltitude()
    }

    // MARK: - Гироскоп / акселерометр

    private func startMotion() {
        guard motionManager.isDeviceMotionAvailable else {
            onAttitude?(0, 0)
            return
        }
        motionManager.deviceMotionUpdateInterval = 1.0 / 60.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] motion, _ in
            guard let self = self, let gravity = motion?.gravity else { return }
            self.handleGravity(x: gravity.x, y: gravity.y, z: gravity.z)
        }
    }

    /// Координаты устройства: +x вправо (портрет), +y вверх, +z из экрана.
    /// Landscape Right (кнопка Home справа): «верх» экрана = +x устройства, «право» экрана = -y.
    private func handleGravity(x: Double, y: Double, z: Double) {
        if !hasGravity {
            gx = x; gy = y; gz = z
            hasGravity = true
        } else {
            gx += (x - gx) * filterAlpha
            gy += (y - gy) * filterAlpha
            gz += (z - gz) * filterAlpha
        }
        let roll = atan2(-gy, -gx)                                   // 0 при горизонтальном положении
        let pitch = asin(max(-1.0, min(1.0, gz))) * 180.0 / Double.pi // камера смотрит по -z
        onAttitude?(roll, pitch)
    }

    // MARK: - Барометр

    private func startAltimeter() {
        guard CMAltimeter.isRelativeAltitudeAvailable() else { barometerActive = false; return }
        let auth = CMAltimeter.authorizationStatus()
        if auth == .denied || auth == .restricted { barometerActive = false; return }

        barometerActive = true
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
            guard let self = self else { return }
            if error != nil {
                self.barometerActive = false
                self.baroAltitude = nil
                self.publishAltitude()
                return
            }
            if let data = data {
                self.baroAltitude = data.relativeAltitude.doubleValue
                self.publishAltitude()
            }
        }
    }

    private func publishAltitude() {
        var s = status
        if let baro = baroAltitude {
            s.altitude = baro
            s.altitudeSource = .barometer
        } else if let gps = gpsAltitude {
            s.altitude = gps
            s.altitudeSource = .gps
        } else {
            s.altitude = nil
            s.altitudeSource = .none
        }
        status = s
    }

    // MARK: - GPS

    private func handleAuthorization(_ auth: CLAuthorizationStatus) {
        switch auth {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .restricted, .denied:
            authDenied = true
            locationManager.stopUpdatingLocation()
            tick()
        case .authorizedAlways, .authorizedWhenInUse:
            authDenied = false
            locationManager.startUpdatingLocation()
        @unknown default:
            break
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard isRunning else { return }
        handleAuthorization(manager.authorizationStatus)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        handle(location: location)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError, clError.code == .denied {
            authDenied = true
            tick()
        }
        // .locationUnknown и прочее: временно, ждем следующих обновлений.
    }

    private func handle(location: CLLocation) {
        guard location.horizontalAccuracy >= 0 else { return }                 // невалидная точка
        guard abs(location.timestamp.timeIntervalSinceNow) < 10 else { return } // кэшированная точка

        lastLocationDate = Date()
        authDenied = false

        let accuracy = location.horizontalAccuracy
        let bars: Int
        switch accuracy {
        case ..<10: bars = 4
        case ..<20: bars = 3
        case ..<65: bars = 2
        default: bars = 1
        }

        var speed: Double? = nil
        if location.speed >= 0 {
            let kmh = location.speed * 3.6
            speed = kmh < 1.5 ? 0 : kmh          // шум GPS на месте
        }

        if location.verticalAccuracy >= 0 {
            if gpsBaseAltitude == nil { gpsBaseAltitude = location.altitude }
            if let base = gpsBaseAltitude { gpsAltitude = location.altitude - base }
        }

        var s = status
        s.gps = .locked
        s.gpsBars = bars
        s.speedKmh = speed
        status = s
        publishAltitude()
    }

    // MARK: - Раз в секунду: батарея и контроль «протухшего» GPS

    private func tick() {
        var s = status

        let level = UIDevice.current.batteryLevel
        s.batteryLevel = level >= 0 ? level : nil
        s.isCharging = UIDevice.current.batteryState == .charging

        if authDenied {
            s.gps = .denied
            s.gpsBars = 0
            s.speedKmh = nil
        } else if let last = lastLocationDate, Date().timeIntervalSince(last) < 5 {
            // свежий фикс, ничего не меняем
        } else {
            s.gps = .searching
            s.gpsBars = 0
            s.speedKmh = nil
        }
        status = s
    }
}
