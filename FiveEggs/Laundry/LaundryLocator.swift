import CoreLocation
import Foundation

struct LaundryCoordinate: Codable, Hashable {
    var latitude: Double
    var longitude: Double
}

extension LaundryCoordinate {
    /// CoreLocation 给出的是 WGS-84，设备服务的附近门店接口要求高德（GCJ-02）坐标
    static func gcj02(fromWGS84 coordinate: CLLocationCoordinate2D) -> LaundryCoordinate {
        let lat = coordinate.latitude
        let lon = coordinate.longitude
        guard lon > 72.004, lon < 137.8347, lat > 0.8293, lat < 55.8271 else {
            return LaundryCoordinate(latitude: lat, longitude: lon)
        }
        let a = 6_378_245.0
        let ee = 0.006_693_421_622_965_943_23
        let pi = Double.pi
        let radLat = lat / 180.0 * pi
        let sinLat = sin(radLat)
        let magic = 1 - ee * sinLat * sinLat
        let sqrtMagic = sqrt(magic)
        let dLat = transformLatitude(lon - 105.0, lat - 35.0) * 180.0 / ((a * (1 - ee)) / (magic * sqrtMagic) * pi)
        let dLon = transformLongitude(lon - 105.0, lat - 35.0) * 180.0 / (a / sqrtMagic * cos(radLat) * pi)
        return LaundryCoordinate(latitude: lat + dLat, longitude: lon + dLon)
    }

    private static func transformLatitude(_ x: Double, _ y: Double) -> Double {
        let pi = Double.pi
        var result: Double = -100.0 + 2.0 * x + 3.0 * y
        result += 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
        result += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        result += (20.0 * sin(y * pi) + 40.0 * sin(y / 3.0 * pi)) * 2.0 / 3.0
        result += (160.0 * sin(y / 12.0 * pi) + 320.0 * sin(y * pi / 30.0)) * 2.0 / 3.0
        return result
    }

    private static func transformLongitude(_ x: Double, _ y: Double) -> Double {
        let pi = Double.pi
        var result: Double = 300.0 + x + 2.0 * y
        result += 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
        result += (20.0 * sin(6.0 * x * pi) + 20.0 * sin(2.0 * x * pi)) * 2.0 / 3.0
        result += (20.0 * sin(x * pi) + 40.0 * sin(x / 3.0 * pi)) * 2.0 / 3.0
        result += (150.0 * sin(x / 12.0 * pi) + 300.0 * sin(x / 30.0 * pi)) * 2.0 / 3.0
        return result
    }
}

enum LaundryLocationResult: Equatable {
    case located(LaundryCoordinate)
    case denied
    case unavailable

    var coordinate: LaundryCoordinate? {
        if case .located(let coordinate) = self { return coordinate }
        return nil
    }
}

/// 一次性定位：必要时请求“使用 App 期间”权限，10 秒内拿不到位置就放弃
@MainActor
final class LaundryLocator: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var authorizationWaiters: [CheckedContinuation<Void, Never>] = []
    private var locationWaiter: CheckedContinuation<CLLocation?, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }

    func locate(timeout: Duration = .seconds(10)) async -> LaundryLocationResult {
        // 缺少 Info.plist 说明时系统不会弹窗，直接按无法定位处理，避免一直等待
        guard Bundle.main.object(forInfoDictionaryKey: "NSLocationWhenInUseUsageDescription") != nil else {
            return .unavailable
        }
        if manager.authorizationStatus == .notDetermined {
            await withCheckedContinuation { continuation in
                authorizationWaiters.append(continuation)
                manager.requestWhenInUseAuthorization()
            }
        }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            break
        case .denied, .restricted:
            return .denied
        default:
            return .unavailable
        }
        if let cached = manager.location, cached.timestamp.timeIntervalSinceNow > -300,
           cached.horizontalAccuracy >= 0, cached.horizontalAccuracy < 1_000 {
            return .located(.gcj02(fromWGS84: cached.coordinate))
        }
        guard let location = await requestLocation(timeout: timeout) else { return .unavailable }
        return .located(.gcj02(fromWGS84: location.coordinate))
    }

    private func requestLocation(timeout: Duration) async -> CLLocation? {
        finishLocation(nil)
        let timer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            self?.finishLocation(nil)
        }
        defer { timer.cancel() }
        return await withCheckedContinuation { continuation in
            locationWaiter = continuation
            manager.requestLocation()
        }
    }

    private func finishLocation(_ location: CLLocation?) {
        locationWaiter?.resume(returning: location)
        locationWaiter = nil
    }

    private func resumeAuthorizationWaiters() {
        guard manager.authorizationStatus != .notDetermined else { return }
        let waiters = authorizationWaiters
        authorizationWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in self.resumeAuthorizationWaiters() }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        let location = locations.last
        Task { @MainActor in self.finishLocation(location) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in self.finishLocation(nil) }
    }
}
