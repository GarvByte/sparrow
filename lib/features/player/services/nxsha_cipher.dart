import 'dart:convert';
import 'dart:math';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'key_config_manager.dart';
import 'key_config_models.dart';

/// Faithful Dart port of the NXSHA v8 XChaCha20-Poly1305 (IETF)
/// route token encryption and decryption algorithm from `ANTIGRAVITY_NXSHA.py`.
class NxshaCipher {
  /// Token version prefix for NXSHA v8 tokens.
  static const String prefix = 'v8.';

  /// Associated Authenticated Data (AAD) bound to NXSHA v8 tokens.
  static const String aadString = 'nxsha-route-token:v8';

  static final Uint8List _aadBytes = Uint8List.fromList(utf8.encode(aadString));

  static const int nonceLength = 24;
  static const int tagLength = 16;
  static const int keyLength = 32;
  static const int minPayloadLength = nonceLength + 1 + tagLength; // 41 bytes

  static final RegExp _b64UrlRe = RegExp(r'^[A-Za-z0-9_-]+$');
  static final RegExp _hexKeyRe = RegExp(r'^[0-9a-fA-F]{64}$');
  static final Random _secureRandom = Random.secure();
  static const DartXchacha20 _cipher = DartXchacha20.poly1305Aead();

  /// Dynamically retrieved key from the centralized local configuration manager.
  static String get keyString => KeyConfigManager.instance.activeKeyOrFallback;

  static Uint8List _decodeHexKey(String hexKey) {
    final trimmed = hexKey.trim();
    if (!_hexKeyRe.hasMatch(trimmed)) {
      throw const FormatException(
        'Invalid encryption key: expected 64 hexadecimal characters (32 bytes).',
      );
    }
    final bytes = Uint8List(keyLength);
    for (var i = 0; i < keyLength; i++) {
      bytes[i] = int.parse(trimmed.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return bytes;
  }

  static Uint8List _generateNonce() {
    final nonce = Uint8List(nonceLength);
    for (var i = 0; i < nonceLength; i++) {
      nonce[i] = _secureRandom.nextInt(256);
    }
    return nonce;
  }

  /// Encrypts bytes, a UTF-8 string, or a JSON-serializable Map/List into a
  /// `v8.<unpadded_base64url_payload>` token using XChaCha20-Poly1305-IETF.
  ///
  /// Matches `encrypt()` in `ANTIGRAVITY_NXSHA.py` exactly:
  /// `nonce (24B) + ciphertext + tag (16B)` encoded as unpadded Base64URL.
  static String encrypt(
    Object data, {
    String? key,
    List<int>? aad,
  }) {
    final Uint8List plaintext;
    if (data is Uint8List) {
      plaintext = data;
    } else if (data is Map || data is List) {
      plaintext = Uint8List.fromList(utf8.encode(jsonEncode(data)));
    } else if (data is String) {
      plaintext = Uint8List.fromList(utf8.encode(data));
    } else {
      throw ArgumentError.value(
        data,
        'data',
        'Unsupported input type. Expected Map, List, String, or Uint8List.',
      );
    }

    if (plaintext.isEmpty) {
      throw ArgumentError('Plaintext must be non-empty');
    }

    final effectiveKey = (key != null && key.isNotEmpty)
        ? key
        : KeyConfigManager.instance.activeKeyOrFallback;
    final keyBytes = _decodeHexKey(effectiveKey);
    final effectiveAad = aad ?? _aadBytes;
    final nonce = _generateNonce();

    final secretBox = _cipher.encryptSync(
      plaintext,
      secretKey: SecretKeyData(keyBytes),
      nonce: nonce,
      aad: effectiveAad,
    );

    final cipherText = secretBox.cipherText;
    final macBytes = secretBox.mac.bytes;
    final combined = Uint8List(
      nonceLength + cipherText.length + macBytes.length,
    );
    combined.setRange(0, nonceLength, nonce);
    combined.setRange(nonceLength, nonceLength + cipherText.length, cipherText);
    combined.setRange(
      nonceLength + cipherText.length,
      combined.length,
      macBytes,
    );

    final body = base64Url.encode(combined).replaceAll('=', '');
    final token = '$prefix$body';
    debugPrint(
      '[NXSHA] encrypt OK | prefix=$prefix | aad=$aadString | '
      'plaintextBytes=${plaintext.length} | nonceBytes=${nonce.length} | '
      'ctBytes=${cipherText.length} | tagBytes=${macBytes.length} | '
      'tokenLen=${token.length}',
    );
    return token;
  }

  /// Decrypts an NXSHA v8 token (`String` or UTF-8 `List<int>`) and returns
  /// the authenticated plaintext bytes.
  ///
  /// Matches `decrypt()` in `ANTIGRAVITY_NXSHA.py` exactly.
  /// Throws [CryptoDecodingException] on any format, length, key, or authentication failure.
  static Uint8List decrypt(
    Object token, {
    String? key,
    List<int>? aad,
  }) {
    final String tokenStr;
    if (token is String) {
      tokenStr = token;
    } else if (token is List<int>) {
      try {
        tokenStr = utf8.decode(token);
      } catch (e) {
        throw CryptoDecodingException('Token bytes are not valid UTF-8', e);
      }
    } else {
      throw const CryptoDecodingException(
        'Token must be a String or UTF-8 bytes',
      );
    }

    if (!tokenStr.startsWith(prefix)) {
      final actualPrefix =
          tokenStr.length >= 8 ? tokenStr.substring(0, 8) : tokenStr;
      debugPrint(
        "[NXSHA] decrypt FAIL | expected prefix='$prefix' | actualPrefix='$actualPrefix' | tokenLen=${tokenStr.length}",
      );
      throw const CryptoDecodingException("Token must start with 'v8.'");
    }

    final body = tokenStr.substring(prefix.length);
    if (body.isEmpty || !_b64UrlRe.hasMatch(body)) {
      debugPrint(
        '[NXSHA] decrypt FAIL | invalid Base64URL body | bodyLen=${body.length}',
      );
      throw const CryptoDecodingException(
        'Token body must be valid unpadded Base64URL',
      );
    }

    if (body.length % 4 == 1) {
      debugPrint(
        '[NXSHA] decrypt FAIL | invalid unpadded Base64URL length=${body.length} (mod 4 == 1)',
      );
      throw const CryptoDecodingException(
        'Invalid unpadded Base64URL length',
      );
    }

    final padLen = (4 - body.length % 4) % 4;
    final padded = body + ('=' * padLen);

    final Uint8List raw;
    try {
      raw = base64Url.decode(padded);
    } catch (e) {
      debugPrint('[NXSHA] decrypt FAIL | Base64URL decode error: $e');
      throw CryptoDecodingException('Invalid Base64URL payload', e);
    }

    if (raw.length < minPayloadLength) {
      debugPrint(
        '[NXSHA] decrypt FAIL | decoded payload too short: ${raw.length} bytes (min $minPayloadLength)',
      );
      throw const CryptoDecodingException(
        'Decoded payload must be at least 41 bytes',
      );
    }

    final nonce = raw.sublist(0, nonceLength);
    final ctAndTag = raw.sublist(nonceLength);
    final cipherText = ctAndTag.sublist(0, ctAndTag.length - tagLength);
    final macBytes = ctAndTag.sublist(ctAndTag.length - tagLength);

    final effectiveKey = (key != null && key.isNotEmpty)
        ? key
        : KeyConfigManager.instance.activeKeyOrFallback;
    final Uint8List keyBytes;
    try {
      keyBytes = _decodeHexKey(effectiveKey);
    } catch (e) {
      debugPrint(
        '[NXSHA] decrypt FAIL | invalid key format (keyLen=${effectiveKey.trim().length}): $e',
      );
      throw CryptoDecodingException('Invalid active encryption key', e);
    }

    final effectiveAad = aad ?? _aadBytes;

    try {
      final decryptedBytes = _cipher.decryptSync(
        SecretBox(
          cipherText,
          nonce: nonce,
          mac: Mac(macBytes),
        ),
        secretKey: SecretKeyData(keyBytes),
        aad: effectiveAad,
      );
      debugPrint(
        '[NXSHA] decrypt OK | rawBytes=${raw.length} | plaintextBytes=${decryptedBytes.length}',
      );
      return Uint8List.fromList(decryptedBytes);
    } catch (e) {
      debugPrint(
        '[NXSHA] decrypt FAIL | AEAD auth/decrypt error (rawBytes=${raw.length}, keyLen=${effectiveKey.trim().length}): $e',
      );
      throw CryptoDecodingException(
        'Failed to decrypt ciphertext with active key',
        e,
      );
    }
  }

  /// Builds the query payload map and encrypts it into an NXSHA v8 token.
  ///
  /// For movies, [season] and [episode] must both be 0.
  /// For TV shows, use the actual selected season and episode numbers.
  /// [provider] is the selected server's scraper value when requesting sources.
  /// [key] can optionally be provided to enforce transactional key snapshot consistency.
  static String buildPayload({
    required String tmdbId,
    required String imdbId,
    required String type,
    required int season,
    required int episode,
    bool exLang = false,
    String? provider,
    String? key,
  }) {
    final Map<String, dynamic> data = {
      'ex_lang': exLang,
      if (provider != null && provider.trim().isNotEmpty)
        'provider': provider.trim(),
      'tmdbId': tmdbId.trim(),
      'imdb_id': imdbId.trim(),
      'type': type.trim(),
      'season': season,
      'episode': episode,
    };

    return encodeRequest(data, key: key);
  }

  /// Encrypts a request payload Map into an NXSHA v8 token (`v8.<base64url>`).
  static String encodeRequest(Map<String, dynamic> data, {String? key}) {
    if (data.isEmpty) return '';

    try {
      const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';

      // Preserve existing Sparrow request payload structure.
      final Map<String, dynamic> payload = {
        ...data,
        '_req_ts': DateTime.now().millisecondsSinceEpoch,
        '_req_salt': String.fromCharCodes(
          Iterable.generate(
            10,
            (_) => chars.codeUnitAt(_secureRandom.nextInt(chars.length)),
          ),
        ),
      };

      debugPrint('[NXSHA] encodeRequest payload: ${jsonEncode(payload)}');
      return encrypt(payload, key: key);
    } catch (e) {
      debugPrint('[NXSHA] encodeRequest ERROR: $e');
      return '';
    }
  }

  /// Decrypts an NXSHA v8 token into a plain text UTF-8 string.
  /// Throws [FormatException] when empty and [CryptoDecodingException] when
  /// cryptographic decryption or format validation fails.
  static String decryptCryptoJs(String ciphertextB64, {String? key}) {
    if (ciphertextB64.trim().isEmpty) {
      throw const FormatException('Ciphertext cannot be empty.');
    }

    final decryptedBytes = decrypt(ciphertextB64, key: key);
    try {
      return utf8.decode(decryptedBytes);
    } catch (e) {
      throw CryptoDecodingException('Decrypted payload is not valid UTF-8', e);
    }
  }
}
