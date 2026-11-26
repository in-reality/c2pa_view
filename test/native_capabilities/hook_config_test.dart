import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../hook/native_capabilities.dart';

void main() {
  test('omitted capabilities retain standalone HTTP and OpenSSL', () {
    expect(c2paCargoFeatures(null), ['c2pa-http', 'c2pa-openssl']);
    expect(c2paCargoFeatures(true, openssl: true), [
      'c2pa-http',
      'c2pa-openssl',
    ]);
  });
  test('HTTP and OpenSSL requests are independent', () {
    expect(c2paCargoFeatures(false), ['c2pa-openssl']);
    expect(c2paCargoFeatures(null, openssl: false), ['c2pa-http']);
    expect(c2paCargoFeatures(false, openssl: false), isEmpty);
  });
  test('invalid HTTP settings fail before Cargo', () {
    for (final value in ['false', 0, [], {}]) {
      expect(() => c2paCargoFeatures(value), throwsFormatException);
    }
  });
  test('invalid OpenSSL settings fail before Cargo', () {
    for (final value in ['false', 0, [], {}]) {
      expect(
        () => c2paCargoFeatures(null, openssl: value),
        throwsFormatException,
      );
    }
  });
  test('binding capability follows Cargo resolution and its lock', () async {
    final root = await Directory.systemTemp.createTemp('viewer-sdk-');
    addTearDown(() => root.delete(recursive: true));
    final packageRoot = root.uri.resolve('frontend/c2pa_view/');
    final rust = Directory.fromUri(packageRoot.resolve('rust/'))
      ..createSync(recursive: true);
    final sdk = Directory.fromUri(root.uri.resolve('forks/c2pa-rs/sdk/'))
      ..createSync(recursive: true);
    final foreign = Directory.fromUri(root.uri.resolve('foreign/'))
      ..createSync();
    for (final directory in [sdk, foreign]) {
      File('${directory.path}/Cargo.toml').writeAsStringSync(
        '[package]\nname = "c2pa"\nversion = "0.91.11"\nedition = "2021"\n[lib]\npath = "lib.rs"\n',
      );
      File('${directory.path}/lib.rs').writeAsStringSync('');
    }
    File('${rust.path}/lib.rs').writeAsStringSync('');
    File('${rust.path}/Cargo.toml').writeAsStringSync(
      '[package]\nname = "viewer"\nversion = "0.1.0"\n'
      '[lib]\npath = "lib.rs"\n[dependencies]\nc2pa = "=0.91.11"\n',
    );
    final config = Directory.fromUri(root.uri.resolve('.cargo/'))..createSync();
    Future<Map<String, dynamic>> resolve(final Directory selected) async {
      File('${config.path}/config.toml').writeAsStringSync(
        '[patch.crates-io]\nc2pa = { path = "${selected.path}" }\n',
      );
      final result = await Process.run('cargo', [
        'metadata',
        '--offline',
        '--format-version',
        '1',
      ], workingDirectory: rust.path);
      expect(result.exitCode, 0, reason: result.stderr.toString());
      expect(File('${rust.path}/Cargo.lock').existsSync(), isTrue);
      return jsonDecode(result.stdout as String) as Map<String, dynamic>;
    }

    final local = await resolve(sdk);
    expect(c2paBindingFeatures(local, packageRoot), ['claim-resource-binding']);
    expect(c2paBindingFeatures(await resolve(foreign), packageRoot), isEmpty);
    final gitSdk = Map<String, dynamic>.from(
      (local['packages'] as List).cast<Map<String, dynamic>>().firstWhere(
        (final p) => p['name'] == 'c2pa',
      ),
    );
    gitSdk['source'] = 'git+https://github.com/in-reality/c2pa-rs';
    expect(
      c2paBindingFeatures({
        'packages': [gitSdk],
      }, packageRoot),
      isEmpty,
    );
    expect(
      () => c2paBindingFeatures({'packages': []}, packageRoot),
      throwsFormatException,
    );
  });
}
