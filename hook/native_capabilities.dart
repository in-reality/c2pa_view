import 'dart:io';

/// Requests optional SDK capabilities; omitted values preserve standalone hooks.
/// Cargo unifies features, so these requests are not runtime domain sandboxes.
List<String> c2paCargoFeatures(final Object? http, {final Object? openssl}) {
  if (http != null && http is! bool) {
    throw const FormatException('c2pa_http must be a boolean');
  }
  if (openssl != null && openssl is! bool) {
    throw const FormatException('c2pa_openssl must be a boolean');
  }
  return [if (http != false) 'c2pa-http', if (openssl != false) 'c2pa-openssl'];
}

/// Enables the local extension only when Cargo actually selected this checkout's
/// SDK. A same-version Git SDK or foreign path override is not equivalent.
List<String> c2paBindingFeatures(
  final Map<String, dynamic> metadata,
  final Uri packageRoot,
) {
  final packages = (metadata['packages'] as List)
      .cast<Map<String, dynamic>>()
      .where((final package) => package['name'] == 'c2pa')
      .toList();
  if (packages.length != 1) {
    throw const FormatException('Expected one resolved C2PA SDK');
  }
  final sdk = packages.single;
  final expected = File(
    packageRoot.resolve('../../forks/c2pa-rs/sdk/Cargo.toml').toFilePath(),
  );
  final actual = File(sdk['manifest_path'] as String);
  return [
    if (sdk['source'] == null &&
        expected.existsSync() &&
        actual.resolveSymbolicLinksSync() ==
            expected.resolveSymbolicLinksSync())
      'claim-resource-binding',
  ];
}
