/// Centralized API configuration constants for Sparrow.
class ApiConfig {
  /// Base URL for the Sparrow backend proxy infrastructure.
  static const String backendBaseUrl =
      'https://sparrow-tmdb-proxy.piratesparrow.workers.dev';

  /// Path for the remote encryption key rotation configuration endpoint.
  static const String keyConfigEndpointPath = '/key';

  /// Hardcoded fallback key retained for backward compatibility and offline resilience.
  static const String defaultKey =
      '333ca4c8f02e08353734f4788fc0171fbcc07e7500e3e8e630c094a184efa1a0';

  /// Initial default version.
  static const int defaultVersion = 1;
}
