import 'dart:async';
// TEMPORARILY DISABLED (using hardcoded algorithm-provided key):
// import 'dart:convert';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import '../../../shared/api.dart';
import 'key_config_models.dart';
// import 'key_config_storage.dart';

/// Centralized manager for remote encryption key configuration, persistent Hive caching,
/// 12-hour periodic version checking, lifecycle management, and rotation safety.
class KeyConfigManager with WidgetsBindingObserver {
  KeyConfigManager._();

  static final KeyConfigManager instance = KeyConfigManager._();

  static const Duration versionCheckInterval = Duration(hours: 12);
  static const Duration requestTimeout = Duration(seconds: 12);

  // ignore: unused_field
  http.Client _client = http.Client();
  KeyConfig? _activeConfig;
  // ignore: unused_field
  bool _initialized = false;
  bool _observerRegistered = false;

  // Active operation reference counts per version (for rotation safety)
  final Map<int, int> _activeVersionLeases = {};

  // Deduplication futures (unused while remote key fetching is commented out)
  // Future<KeyRefreshResult>? _inFlightRefresh;
  // Future<void>? _inFlightVersionCheck;

  /// Visible for testing to inject custom mock HTTP client.
  @visibleForTesting
  void setClientForTesting(http.Client client) {
    _client = client;
  }

  /// Visible for testing to set the active config directly.
  @visibleForTesting
  void setActiveConfigForTesting(KeyConfig? config) {
    _activeConfig = config;
    _initialized = true;
  }

  /// Visible for testing to reset manager state completely between test cases.
  @visibleForTesting
  void resetForTesting() {
    _initialized = false;
    _activeConfig = null;
    // _inFlightRefresh = null;
    // _inFlightVersionCheck = null;
    _activeVersionLeases.clear();
  }

  /// Whether a valid key configuration is currently active in memory.
  bool get hasKeyConfig => _activeConfig != null && _activeConfig!.isValid;

  /// Returns the current active configuration snapshot, or null if unconfigured.
  KeyConfig? get activeConfig => _activeConfig;

  /// Convenient getter for the active key string — always returns [ApiConfig.defaultKey]
  /// while remote/offline key checking is commented out.
  String get activeKeyOrFallback {
    // TEMPORARILY DISABLED (using hardcoded algorithm-provided key):
    // if (_activeConfig != null && _activeConfig!.isValid) {
    //   return _activeConfig!.key;
    // }
    return ApiConfig.defaultKey;
  }

  /// Initializes key configuration directly with the algorithm-provided [ApiConfig.defaultKey].
  /// Offline Hive key checking and remote server key fetching are temporarily commented out.
  Future<void> init({bool registerLifecycleObserver = true}) async {
    if (_initialized) return;

    // TEMPORARILY DISABLED: Offline Hive key check & remote server key fetch.
    // await KeyConfigStorage.init();
    // final cached = await KeyConfigStorage.loadConfig();
    //
    // if (cached != null && cached.isValid) {
    //   // Case A: Key already exists in Hive
    //   _activeConfig = cached;
    //   _initialized = true;
    //   debugPrint(
    //     'KeyConfigManager: Loaded cached key config v${cached.version} from Hive',
    //   );
    //
    //   // Check if 12 hours have elapsed since last successful check
    //   if (isCheckDue) {
    //     unawaited(checkVersionIfDue());
    //   }
    // } else {
    //   // Case B: Key does not exist in Hive
    //   debugPrint('KeyConfigManager: No cached key found. Performing initial remote fetch...');
    //   final result = await _fetchRemoteConfig();
    //   if (result != null && result.isValid) {
    //     await KeyConfigStorage.saveConfig(result);
    //     _activeConfig = result;
    //     _initialized = true;
    //     debugPrint(
    //       'KeyConfigManager: Initial remote key config v${result.version} fetched and persisted',
    //     );
    //   } else {
    //     // Handle failure to fetch on fresh install
    //     _initialized = true;
    //     debugPrint('KeyConfigManager: Failed to fetch initial remote key config. Unconfigured.');
    //   }
    // }

    _activeConfig = KeyConfig(
      version: ApiConfig.defaultVersion,
      key: ApiConfig.defaultKey,
      lastCheckedTimestamp: DateTime.now().millisecondsSinceEpoch,
    );
    _initialized = true;
    debugPrint(
      'KeyConfigManager: Using built-in algorithm key (v${ApiConfig.defaultVersion}); offline/remote key checks disabled.',
    );

    if (registerLifecycleObserver && !_observerRegistered) {
      try {
        WidgetsBinding.instance.addObserver(this);
        _observerRegistered = true;
      } catch (e) {
        debugPrint('KeyConfigManager: Lifecycle observer registration skipped: $e');
      }
    }
  }

  /// Acquires an immutable configuration snapshot for a resolution transaction.
  /// Temporarily always uses the built-in algorithm key [ApiConfig.defaultKey].
  KeyConfig acquireConfig() {
    // TEMPORARILY DISABLED: Require remote/cached key config.
    // if (_activeConfig == null || !_activeConfig!.isValid) {
    //   throw const KeyConfigException(
    //     'Resolver configuration error: Unable to load encryption key.',
    //   );
    // }

    final snapshot = KeyConfig(
      version: ApiConfig.defaultVersion,
      key: ApiConfig.defaultKey,
      lastCheckedTimestamp:
          _activeConfig?.lastCheckedTimestamp ??
          DateTime.now().millisecondsSinceEpoch,
    );
    _activeConfig = snapshot;
    _activeVersionLeases[snapshot.version] =
        (_activeVersionLeases[snapshot.version] ?? 0) + 1;
    return snapshot;
  }

  /// Releases an operation lease when a resolution transaction concludes.
  void releaseConfig(KeyConfig snapshot) {
    final currentCount = _activeVersionLeases[snapshot.version] ?? 0;
    if (currentCount <= 1) {
      _activeVersionLeases.remove(snapshot.version);
    } else {
      _activeVersionLeases[snapshot.version] = currentCount - 1;
    }
  }

  /// Reports the count of active operations currently referencing a specific version.
  int activeLeasesForVersion(int version) => _activeVersionLeases[version] ?? 0;

  /// Whether a 12-hour background version check is due (disabled while using built-in key).
  bool get isCheckDue {
    // TEMPORARILY DISABLED: Offline 12-hour key version check.
    // if (_activeConfig == null) return true;
    // final now = DateTime.now().millisecondsSinceEpoch;
    // final elapsed = now - _activeConfig!.lastCheckedTimestamp;
    // return elapsed >= versionCheckInterval.inMilliseconds;
    return false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // TEMPORARILY DISABLED: Resume key version check.
    // if (state == AppLifecycleState.resumed) {
    //   if (isCheckDue) {
    //     debugPrint(
    //       'KeyConfigManager: App resumed and 12-hour interval elapsed. Triggering check...',
    //     );
    //     unawaited(checkVersionIfDue());
    //   }
    // }
  }

  /// Triggers a lightweight background version check if at least 12 hours have elapsed.
  /// Temporarily disabled while using the built-in algorithm key.
  Future<void> checkVersionIfDue() async {
    // TEMPORARILY DISABLED: Offline/remote key version check.
    // if (!isCheckDue) return;
    //
    // if (_inFlightVersionCheck != null) {
    //   return _inFlightVersionCheck!;
    // }
    //
    // final future = _executeVersionCheck();
    // _inFlightVersionCheck = future;
    //
    // try {
    //   await future;
    // } finally {
    //   _inFlightVersionCheck = null;
    // }
    return;
  }

  // TEMPORARILY DISABLED: Remote key version matching and update.
  // Future<void> _executeVersionCheck() async {
  //   try {
  //     final remoteConfig = await _fetchRemoteConfig();
  //     if (remoteConfig == null || !remoteConfig.isValid) {
  //       debugPrint('KeyConfigManager: Version check request failed or returned invalid data.');
  //       return;
  //     }
  //
  //     final now = DateTime.now().millisecondsSinceEpoch;
  //
  //     if (_activeConfig != null &&
  //         _activeConfig!.version == remoteConfig.version &&
  //         _activeConfig!.key == remoteConfig.key) {
  //       debugPrint(
  //         'KeyConfigManager: Remote key version ${remoteConfig.version} unchanged. Updating check timestamp.',
  //       );
  //       await KeyConfigStorage.updateLastChecked(now);
  //       _activeConfig = _activeConfig!.copyWith(lastCheckedTimestamp: now);
  //     } else {
  //       debugPrint(
  //         'KeyConfigManager: New key version detected (${remoteConfig.version}). Activating...',
  //       );
  //       final staged = remoteConfig.copyWith(lastCheckedTimestamp: now);
  //       final saved = await KeyConfigStorage.saveConfig(staged);
  //       if (saved) {
  //         _activeConfig = staged;
  //         debugPrint(
  //           'KeyConfigManager: Key rotated successfully to v${staged.version}',
  //         );
  //       }
  //     }
  //   } catch (e) {
  //     debugPrint('KeyConfigManager._executeVersionCheck error: $e');
  //   }
  // }

  /// Forces an immediate backend key fetch regardless of the 12-hour interval.
  /// Temporarily disabled while using the built-in algorithm key.
  Future<KeyRefreshResult> forceRefresh() async {
    // TEMPORARILY DISABLED: Remote key force refresh.
    // if (_inFlightRefresh != null) {
    //   debugPrint('KeyConfigManager: Reusing existing in-flight force refresh request');
    //   return _inFlightRefresh!;
    // }
    //
    // final future = _executeForceRefresh();
    // _inFlightRefresh = future;
    //
    // try {
    //   return await future;
    // } finally {
    //   _inFlightRefresh = null;
    // }
    debugPrint(
      'KeyConfigManager: Remote key refresh disabled; using built-in algorithm key.',
    );
    return KeyRefreshResult.noChange;
  }

  // TEMPORARILY DISABLED: Remote key force refresh execution.
  // Future<KeyRefreshResult> _executeForceRefresh() async {
  //   try {
  //     final remoteConfig = await _fetchRemoteConfig();
  //     if (remoteConfig == null || !remoteConfig.isValid) {
  //       debugPrint('KeyConfigManager: Force refresh failed (invalid or unreachable remote response)');
  //       return KeyRefreshResult.failed;
  //     }
  //
  //     final now = DateTime.now().millisecondsSinceEpoch;
  //
  //     if (_activeConfig != null &&
  //         _activeConfig!.version == remoteConfig.version &&
  //         _activeConfig!.key == remoteConfig.key) {
  //       await KeyConfigStorage.updateLastChecked(now);
  //       _activeConfig = _activeConfig!.copyWith(lastCheckedTimestamp: now);
  //       debugPrint('KeyConfigManager: Force refresh: Key is already up to date (v${remoteConfig.version})');
  //       return KeyRefreshResult.noChange;
  //     }
  //
  //     final staged = remoteConfig.copyWith(lastCheckedTimestamp: now);
  //     final saved = await KeyConfigStorage.saveConfig(staged);
  //     if (saved) {
  //       _activeConfig = staged;
  //       debugPrint('KeyConfigManager: Force refresh: Rotated to new key v${staged.version}');
  //       return KeyRefreshResult.updated;
  //     }
  //
  //     return KeyRefreshResult.failed;
  //   } catch (e) {
  //     debugPrint('KeyConfigManager._executeForceRefresh error: $e');
  //     return KeyRefreshResult.failed;
  //   }
  // }

  // TEMPORARILY DISABLED: Remote key server fetch.
  // Map<String, String> get _headers => {
  //       'Accept': 'application/json, text/plain, */*',
  //       'User-Agent':
  //           'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
  //     };
  //
  // Future<KeyConfig?> _fetchRemoteConfig() async {
  //   final uri = Uri.parse(
  //     '${ApiConfig.backendBaseUrl}${ApiConfig.keyConfigEndpointPath}',
  //   );
  //
  //   int attempt = 0;
  //   const maxAttempts = 3;
  //
  //   while (attempt < maxAttempts) {
  //     attempt++;
  //     try {
  //       final response = await _client
  //           .get(uri, headers: _headers)
  //           .timeout(requestTimeout);
  //
  //       if (response.statusCode == 200) {
  //         final dynamic bodyJson = jsonDecode(response.body);
  //         if (bodyJson is Map) {
  //           final parsed = KeyConfig.fromMap(bodyJson);
  //           if (parsed.isValid && parsed.key.length >= 16) {
  //             return parsed;
  //           }
  //         }
  //         debugPrint('KeyConfigManager: Malformed remote response format');
  //         return null;
  //       }
  //
  //       if (response.statusCode >= 500 && attempt < maxAttempts) {
  //         await Future.delayed(Duration(milliseconds: 300 * attempt));
  //         continue;
  //       }
  //
  //       return null;
  //     } catch (e) {
  //       if (attempt < maxAttempts) {
  //         await Future.delayed(Duration(milliseconds: 300 * attempt));
  //         continue;
  //       }
  //       return null;
  //     }
  //   }
  //
  //   return null;
  // }

  /// Cleans up observers and resources.
  void dispose() {
    if (_observerRegistered) {
      try {
        WidgetsBinding.instance.removeObserver(this);
        _observerRegistered = false;
      } catch (_) {}
    }
  }
}
