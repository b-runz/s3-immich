import Foundation

class PermissionApiImpl: PermissionApi {
  func hasManageMediaPermission() throws -> Bool {
    return false
  }

  func requestManageMediaPermission(completion: @escaping (Result<Bool, Error>) -> Void) {
    completion(.success(false))
  }

  func manageMediaPermission(completion: @escaping (Result<Bool, Error>) -> Void) {
    completion(.success(false))
  }

  // The backup-readiness gate is Android-only: iOS has no equivalent per-app
  // metered-background firewall or Doze allowlist, so these report "satisfied"
  // and the gate is inert. The Dart-side guard also short-circuits on non-Android
  // before any of this is reached.
  func isIgnoringBatteryOptimizations() throws -> Bool {
    return true
  }

  func requestIgnoreBatteryOptimizations(completion: @escaping (Result<Bool, Error>) -> Void) {
    completion(.success(true))
  }

  func getBackgroundDataStatus() throws -> BackgroundDataStatus {
    return .unrestricted
  }

  func openBackgroundDataSettings() throws {
    // No-op.
  }
}
