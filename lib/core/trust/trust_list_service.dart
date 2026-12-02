import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:http/http.dart' as http;

/// No complete trust-list pair is available; validation must not downgrade to
/// implicit anchorless verification. A later initialize/refresh can recover.
class TrustListUnavailableException implements Exception {
  /// Creates a non-sensitive trust availability failure.
  const TrustListUnavailableException();

  @override
  String toString() =>
      'C2PA trust lists are unavailable. Try again when online.';
}

/// Fetches, caches, and serves C2PA trust list PEM bundles.
///
/// On native platforms (when [cacheDirectory] is provided), the lists are
/// persisted locally and refreshed at [refreshInterval]. On web (or when
/// no cache directory is set) the lists are held in memory only.
class TrustListService {
  /// Creates a [TrustListService].
  ///
  /// [cacheDirectory] should point to a writable directory (e.g. from
  /// `path_provider`'s `getApplicationDocumentsDirectory()`). Pass null
  /// on web or when no local caching is needed.
  TrustListService({
    this.cacheDirectory,
    this.refreshInterval = const Duration(days: 7),
    http.Client? httpClient,
  }) : _httpClient = httpClient ?? http.Client();

  static const c2paTrustListUrl =
      'https://raw.githubusercontent.com/c2pa-org/conformance-public/main/trust-list/C2PA-TRUST-LIST.pem';
  static const tsaTrustListUrl =
      'https://raw.githubusercontent.com/c2pa-org/conformance-public/main/trust-list/C2PA-TSA-TRUST-LIST.pem';

  // Legacy combined cache cannot recover purpose; refetch the two origins.
  static const _cacheFileName = 'c2pa_manifest_trust_anchors.pem';
  static const _tsaCacheFileName = 'c2pa_tsa_trust_anchors.pem';
  static const _cacheTimestampFileName = 'c2pa_trust_anchors_ts.txt';

  /// Local directory for caching trust lists, or null to disable caching.
  final String? cacheDirectory;

  final Duration refreshInterval;
  final http.Client _httpClient;

  String? _cachedPem;
  String? _cachedTimestampPem;

  /// Whether a trust list is currently available (either from cache or fetch).
  bool get isAvailable => _cachedPem != null && _cachedTimestampPem != null;

  /// Legacy nullable manifest-signing anchors. Null does not establish trust.
  /// Use [requireTrustMaterial] before verification that requires these lists.
  String? get trustAnchorsPem => _cachedPem;

  /// Legacy nullable TSA anchors. Null does not establish trust.
  /// Use [requireTrustMaterial] before verification that requires these lists.
  String? get timestampTrustAnchorsPem => _cachedTimestampPem;

  /// Returns a complete pair, or explicitly refuses verification while absent.
  ///
  /// Unlike the legacy nullable getters, this never permits a missing list to
  /// select a backend's compatibility mode without configured trust material.
  ({String trustAnchorsPem, String timestampTrustAnchorsPem})
  requireTrustMaterial() {
    if (!isAvailable) {
      throw const TrustListUnavailableException();
    }
    return (
      trustAnchorsPem: _cachedPem!,
      timestampTrustAnchorsPem: _cachedTimestampPem!,
    );
  }

  /// Attempt to load trust lists: first from local cache, then from network.
  ///
  /// Returns `true` if a trust list is now available.
  Future<bool> initialize() async {
    if (cacheDirectory != null) {
      final cached = _readLocalCache();
      if (cached != null) {
        _cachedPem = cached.$1;
        _cachedTimestampPem = cached.$2;
        _maybeRefreshInBackground();
        return true;
      }
    }

    return _fetchAndCache();
  }

  /// Force a fresh fetch from the network.
  Future<bool> refresh() => _fetchAndCache();

  Future<bool> _fetchAndCache() async {
    try {
      final c2paPem = await _fetchPem(c2paTrustListUrl);
      final tsaPem = await _fetchPem(tsaTrustListUrl);
      _cachedPem = c2paPem;
      _cachedTimestampPem = tsaPem;

      if (cacheDirectory != null) {
        _writeLocalCache(c2paPem, tsaPem);
      }
      return true;
    } on Object catch (error, stackTrace) {
      developer.log(
        'trust_list_fetch_failed',
        name: 'c2pa_view.trust',
        error: error.runtimeType,
        stackTrace: stackTrace,
        level: 1000,
      );
      return false;
    }
  }

  static void _validatePem(final String pem) {
    if (!pem.contains('-----BEGIN CERTIFICATE-----') ||
        !pem.contains('-----END CERTIFICATE-----')) {
      throw const FormatException('Trust list contains no PEM certificates');
    }
  }

  Future<String> _fetchPem(String url) async {
    final response = await _httpClient
        .get(Uri.parse(url))
        .timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw HttpException('HTTP ${response.statusCode} fetching $url');
    }
    _validatePem(response.body);
    return response.body;
  }

  (String, String)? _readLocalCache() {
    try {
      final file = File('$cacheDirectory/$_cacheFileName');
      final tsaFile = File('$cacheDirectory/$_tsaCacheFileName');
      if (!file.existsSync() || !tsaFile.existsSync()) {
        return null;
      }
      final pem = file.readAsStringSync();
      final tsaPem = tsaFile.readAsStringSync();
      _validatePem(pem);
      _validatePem(tsaPem);
      return (pem, tsaPem);
    } on Object catch (error, stackTrace) {
      developer.log(
        'trust_list_cache_read_failed',
        name: 'c2pa_view.trust',
        error: error.runtimeType,
        stackTrace: stackTrace,
        level: 900,
      );
      return null;
    }
  }

  void _writeLocalCache(final String pem, final String timestampPem) {
    try {
      final file = File('$cacheDirectory/$_cacheFileName');
      file.writeAsStringSync(pem);
      File(
        '$cacheDirectory/$_tsaCacheFileName',
      ).writeAsStringSync(timestampPem);

      final tsFile = File('$cacheDirectory/$_cacheTimestampFileName');
      tsFile.writeAsStringSync(DateTime.now().toUtc().toIso8601String());
    } on Object catch (error, stackTrace) {
      developer.log(
        'trust_list_cache_write_failed',
        name: 'c2pa_view.trust',
        error: error.runtimeType,
        stackTrace: stackTrace,
        level: 900,
      );
    }
  }

  void _maybeRefreshInBackground() {
    try {
      final tsFile = File('$cacheDirectory/$_cacheTimestampFileName');
      if (!tsFile.existsSync()) {
        unawaited(_fetchAndCache());
        return;
      }
      final tsStr = tsFile.readAsStringSync();
      final lastFetch = DateTime.tryParse(tsStr);
      if (lastFetch == null ||
          DateTime.now().toUtc().difference(lastFetch) > refreshInterval) {
        unawaited(_fetchAndCache());
      }
    } on Object catch (error, stackTrace) {
      developer.log(
        'trust_list_cache_timestamp_failed',
        name: 'c2pa_view.trust',
        error: error.runtimeType,
        stackTrace: stackTrace,
        level: 900,
      );
      unawaited(_fetchAndCache());
    }
  }
}
