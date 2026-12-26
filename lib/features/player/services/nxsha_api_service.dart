import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../../shared/api.dart';
import '../models/playback_context.dart';
import '../models/resolved_source.dart';
import '../models/server_item.dart';
import 'key_config_manager.dart';
import 'key_config_models.dart';
import 'nxsha_cipher.dart';

/// Service responsible for communicating with `nxsha.space` APIs:
/// fetching the server list and resolving streaming sources for providers.
class NxshaApiService {
  final http.Client _client;
  final KeyConfigManager _keyConfigManager;

  NxshaApiService({
    http.Client? client,
    KeyConfigManager? keyConfigManager,
  })  : _client = client ?? http.Client(),
        _keyConfigManager = keyConfigManager ?? KeyConfigManager.instance;

  static const String _baseUrl = 'https://nxsha.space/api';
  static const String _referer = 'https://nxsha.space/';
  static const String _userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  Map<String, String> get _headers => {
        'Referer': _referer,
        'User-Agent': _userAgent,
        'Accept': 'application/json, text/plain, */*',
      };

  /// Fetches the server list for a given [PlaybackContext].
  /// On cryptographic decoding failure, automatically attempts a single key refresh & retry.
  Future<List<ServerItem>> fetchServers(
    PlaybackContext context, {
    Duration timeout = const Duration(seconds: 12),
    bool isRetry = false,
  }) async {
    final KeyConfig configSnapshot;
    try {
      configSnapshot = _keyConfigManager.acquireConfig();
    } catch (_) {
      rethrow;
    }

    try {
      return await _executeFetchServers(
        context,
        configSnapshot,
        timeout: timeout,
      );
    } on CryptoDecodingException {
      if (!isRetry) {
        debugPrint(
          'NxshaApiService: Crypto decoding failed on fetchServers. Attempting key recovery...',
        );
        final refreshResult = await _keyConfigManager.forceRefresh();
        if (refreshResult == KeyRefreshResult.updated) {
          debugPrint(
            'NxshaApiService: Key rotated after failure. Retrying fetchServers once...',
          );
          return await fetchServers(context, timeout: timeout, isRetry: true);
        }
      }
      throw const CryptoDecodingException('Decoding algorithm failed');
    } finally {
      _keyConfigManager.releaseConfig(configSnapshot);
    }
  }

  Future<List<ServerItem>> _executeFetchServers(
    PlaybackContext context,
    KeyConfig configSnapshot, {
    required Duration timeout,
  }) async {
    final matchesDefaultV8 =
        configSnapshot.key.trim().toLowerCase() == ApiConfig.defaultKey;
    debugPrint(
      '[NXSHA] fetchServers START | tmdbId=${context.tmdbId} | '
      'imdbId=${context.imdbId} | type=${context.type} | '
      'season=${context.season} | episode=${context.episode} | '
      'keyVersion=${configSnapshot.version} | '
      'keyLen=${configSnapshot.key.trim().length} | '
      'matchesDefaultV8=$matchesDefaultV8',
    );

    final qValue = NxshaCipher.buildPayload(
      tmdbId: context.tmdbId,
      imdbId: context.imdbId,
      type: context.type,
      season: context.season,
      episode: context.episode,
      exLang: false,
      key: configSnapshot.key,
    );

    if (qValue.isEmpty) {
      debugPrint('[NXSHA] fetchServers ERROR: generated q payload is empty');
      throw const FormatException('Failed to generate encoded query payload.');
    }

    final uri = Uri.parse('$_baseUrl/servers?q=$qValue');
    debugPrint('[NXSHA] fetchServers URL: $uri');

    final http.Response response;
    try {
      response = await _client.get(uri, headers: _headers).timeout(timeout);
    } on TimeoutException {
      debugPrint('[NXSHA] fetchServers TIMEOUT after ${timeout.inSeconds}s');
      throw TimeoutException('Connection timed out while fetching server list.');
    } catch (e) {
      debugPrint('[NXSHA] fetchServers NETWORK ERROR: $e');
      throw Exception('Network error while requesting server list: $e');
    }

    debugPrint(
      '[NXSHA] fetchServers HTTP ${response.statusCode} ${response.reasonPhrase ?? ''} | bodyLen=${response.body.length}',
    );

    if (response.statusCode != 200) {
      final preview = response.body.length > 500
          ? '${response.body.substring(0, 500)}...'
          : response.body;
      debugPrint('[NXSHA] fetchServers ERROR BODY: $preview');
      throw http.ClientException(
        'Server list API returned HTTP ${response.statusCode}: ${response.reasonPhrase ?? ''}',
        uri,
      );
    }

    final dynamic bodyJson;
    try {
      bodyJson = jsonDecode(response.body);
    } catch (e) {
      final preview = response.body.length > 300
          ? '${response.body.substring(0, 300)}...'
          : response.body;
      debugPrint('[NXSHA] fetchServers MALFORMED JSON: $e | body=$preview');
      throw const FormatException('Malformed JSON response from server API.');
    }

    if (bodyJson is! Map) {
      debugPrint('[NXSHA] fetchServers INVALID JSON TYPE: ${bodyJson.runtimeType}');
      throw const FormatException('Invalid JSON format: expected Map.');
    }

    final String? responseHash = bodyJson['_hash'] ?? bodyJson['hash'];
    if (responseHash == null || responseHash.isEmpty) {
      debugPrint('[NXSHA] fetchServers MISSING _hash | keys=${bodyJson.keys.toList()}');
      throw const FormatException("Missing '_hash' field in server response.");
    }

    final hashPrefix =
        responseHash.length >= 8 ? responseHash.substring(0, 8) : responseHash;
    debugPrint(
      "[NXSHA] fetchServers _hash received | len=${responseHash.length} | prefix='$hashPrefix'",
    );

    final String decryptedJsonStr;
    try {
      decryptedJsonStr = NxshaCipher.decryptCryptoJs(
        responseHash,
        key: configSnapshot.key,
      );
    } catch (e) {
      debugPrint('[NXSHA] fetchServers DECRYPT ERROR: $e');
      if (e is CryptoDecodingException) {
        rethrow;
      }
      throw CryptoDecodingException(
        'Failed to decrypt server list hash (hashLen=${responseHash.length}): $e',
      );
    }

    final dynamic parsedData;
    try {
      parsedData = jsonDecode(decryptedJsonStr);
    } catch (e) {
      debugPrint(
        '[NXSHA] fetchServers DECRYPTED JSON PARSE ERROR (len=${decryptedJsonStr.length}): $e',
      );
      throw FormatException(
        'Decrypted data (len=${decryptedJsonStr.length}) is not valid JSON: $e',
      );
    }

    if (parsedData is! Map) {
      debugPrint(
        '[NXSHA] fetchServers DECRYPTED DATA NOT MAP: ${parsedData.runtimeType}',
      );
      throw const FormatException('Decrypted JSON is not a Map.');
    }

    final rawList = parsedData['servers'] ?? parsedData['data'];
    if (rawList is! List) {
      debugPrint(
        '[NXSHA] fetchServers NO SERVER LIST | keys=${parsedData.keys.toList()}',
      );
      return [];
    }

    final List<ServerItem> servers = [];
    for (final item in rawList) {
      if (item is Map) {
        final serverMap = Map<String, dynamic>.from(item);
        final server = ServerItem.fromJson(serverMap);
        // Per Part 1.C: Skip when web_support is explicitly false.
        if (server.webSupport) {
          servers.add(server);
        }
      }
    }

    debugPrint(
      '[NXSHA] fetchServers SUCCESS | total=${rawList.length} | webSupported=${servers.length}',
    );
    return servers;
  }

  /// Fetches and resolves stream source URLs for a specific provider/scraper.
  /// On cryptographic decoding failure, automatically attempts a single key refresh & retry.
  Future<List<ResolvedSource>> fetchSources(
    PlaybackContext context,
    String provider, {
    Duration timeout = const Duration(seconds: 12),
    bool isRetry = false,
  }) async {
    final cleanProvider = provider.trim();
    if (cleanProvider.isEmpty) {
      throw ArgumentError('Provider scraper cannot be empty.');
    }

    final KeyConfig configSnapshot;
    try {
      configSnapshot = _keyConfigManager.acquireConfig();
    } catch (_) {
      rethrow;
    }

    try {
      return await _executeFetchSources(
        context,
        cleanProvider,
        configSnapshot,
        timeout: timeout,
      );
    } on CryptoDecodingException {
      if (!isRetry) {
        debugPrint(
          'NxshaApiService: Crypto decoding failed on fetchSources for $cleanProvider. Attempting key recovery...',
        );
        final refreshResult = await _keyConfigManager.forceRefresh();
        if (refreshResult == KeyRefreshResult.updated) {
          debugPrint(
            'NxshaApiService: Key rotated after failure. Retrying fetchSources once...',
          );
          return await fetchSources(
            context,
            cleanProvider,
            timeout: timeout,
            isRetry: true,
          );
        }
      }
      throw const CryptoDecodingException('Decoding algorithm failed');
    } finally {
      _keyConfigManager.releaseConfig(configSnapshot);
    }
  }

  Future<List<ResolvedSource>> _executeFetchSources(
    PlaybackContext context,
    String cleanProvider,
    KeyConfig configSnapshot, {
    required Duration timeout,
  }) async {
    final matchesDefaultV8 =
        configSnapshot.key.trim().toLowerCase() == ApiConfig.defaultKey;
    debugPrint(
      '[NXSHA] fetchSources START | provider=$cleanProvider | '
      'tmdbId=${context.tmdbId} | imdbId=${context.imdbId} | '
      'type=${context.type} | season=${context.season} | '
      'episode=${context.episode} | keyVersion=${configSnapshot.version} | '
      'keyLen=${configSnapshot.key.trim().length} | '
      'matchesDefaultV8=$matchesDefaultV8',
    );

    final qValue = NxshaCipher.buildPayload(
      tmdbId: context.tmdbId,
      imdbId: context.imdbId,
      type: context.type,
      season: context.season,
      episode: context.episode,
      exLang: false,
      provider: cleanProvider,
      key: configSnapshot.key,
    );

    if (qValue.isEmpty) {
      debugPrint(
        '[NXSHA] fetchSources ERROR ($cleanProvider): generated q payload is empty',
      );
      throw const FormatException('Failed to generate encoded source payload.');
    }

    final uri = Uri.parse('$_baseUrl/sources?q=$qValue');
    debugPrint('[NXSHA] fetchSources URL ($cleanProvider): $uri');

    final http.Response response;
    try {
      response = await _client.get(uri, headers: _headers).timeout(timeout);
    } on TimeoutException {
      debugPrint(
        '[NXSHA] fetchSources TIMEOUT ($cleanProvider) after ${timeout.inSeconds}s',
      );
      throw TimeoutException('Source resolution timed out for $cleanProvider.');
    } catch (e) {
      debugPrint('[NXSHA] fetchSources NETWORK ERROR ($cleanProvider): $e');
      throw Exception('Network error resolving sources for $cleanProvider: $e');
    }

    debugPrint(
      '[NXSHA] fetchSources HTTP ${response.statusCode} ${response.reasonPhrase ?? ''} ($cleanProvider) | bodyLen=${response.body.length}',
    );

    if (response.statusCode != 200) {
      final preview = response.body.length > 500
          ? '${response.body.substring(0, 500)}...'
          : response.body;
      debugPrint('[NXSHA] fetchSources ERROR BODY ($cleanProvider): $preview');
      throw http.ClientException(
        'Sources API for $cleanProvider returned HTTP ${response.statusCode}',
        uri,
      );
    }

    final dynamic bodyJson;
    try {
      bodyJson = jsonDecode(response.body);
    } catch (e) {
      final preview = response.body.length > 300
          ? '${response.body.substring(0, 300)}...'
          : response.body;
      debugPrint(
        '[NXSHA] fetchSources MALFORMED JSON ($cleanProvider): $e | body=$preview',
      );
      throw const FormatException('Malformed JSON response from sources API.');
    }

    if (bodyJson is! Map) {
      debugPrint(
        '[NXSHA] fetchSources INVALID JSON TYPE ($cleanProvider): ${bodyJson.runtimeType}',
      );
      throw const FormatException('Invalid JSON format: expected Map.');
    }

    final String? responseHash = bodyJson['_hash'] ?? bodyJson['hash'];
    if (responseHash == null || responseHash.isEmpty) {
      debugPrint(
        '[NXSHA] fetchSources MISSING _hash ($cleanProvider) | keys=${bodyJson.keys.toList()}',
      );
      throw FormatException(
        "Missing '_hash' field in source response for $cleanProvider.",
      );
    }

    final hashPrefix =
        responseHash.length >= 8 ? responseHash.substring(0, 8) : responseHash;
    debugPrint(
      "[NXSHA] fetchSources _hash received ($cleanProvider) | len=${responseHash.length} | prefix='$hashPrefix'",
    );

    final String decryptedJsonStr;
    try {
      decryptedJsonStr = NxshaCipher.decryptCryptoJs(
        responseHash,
        key: configSnapshot.key,
      );
    } catch (e) {
      debugPrint('[NXSHA] fetchSources DECRYPT ERROR ($cleanProvider): $e');
      if (e is CryptoDecodingException) {
        rethrow;
      }
      throw CryptoDecodingException(
        'Failed to decrypt sources hash for $cleanProvider (hashLen=${responseHash.length}): $e',
      );
    }

    final dynamic parsedData;
    try {
      parsedData = jsonDecode(decryptedJsonStr);
    } catch (e) {
      debugPrint(
        '[NXSHA] fetchSources DECRYPTED JSON PARSE ERROR ($cleanProvider, len=${decryptedJsonStr.length}): $e',
      );
      throw FormatException(
        'Decrypted sources for $cleanProvider (len=${decryptedJsonStr.length}) is not valid JSON: $e',
      );
    }

    if (parsedData is! Map) {
      debugPrint(
        '[NXSHA] fetchSources DECRYPTED DATA NOT MAP ($cleanProvider): ${parsedData.runtimeType}',
      );
      return [];
    }

    final rawSources = parsedData['sources'] ?? parsedData['data'];
    if (rawSources is! List) {
      debugPrint(
        '[NXSHA] fetchSources NO SOURCE LIST ($cleanProvider) | keys=${parsedData.keys.toList()}',
      );
      return [];
    }

    final List<ResolvedSource> sources = [];
    for (final item in rawSources) {
      if (item is Map) {
        final src = ResolvedSource.fromJson(
          Map<String, dynamic>.from(item),
          defaultProvider: cleanProvider,
        );
        // Enforce language policy: only include Hindi & English sources
        if (src.isValidUrl && src.isSupportedLanguage) {
          sources.add(src);
        }
      }
    }

    debugPrint(
      '[NXSHA] fetchSources SUCCESS ($cleanProvider) | total=${rawSources.length} | playable=${sources.length}',
    );
    return sources;
  }
}
