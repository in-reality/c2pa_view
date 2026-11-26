import 'dart:convert';
import 'dart:typed_data';
import 'package:c2pa_view/c2pa_view.dart';
import 'package:c2pa_view/src/rust/api/resources.dart';
import 'package:flutter_test/flutter_test.dart';
import 'fixtures/assertion_resource_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('actual current SDK output remains a valid media display', () async {
    // Older standalone SDK builds cannot report performed binding evidence.
    // ignore: do_not_use_environment
    const enabled = bool.fromEnvironment('CLAIM_RESOURCE_BINDING');
    final store = await ManifestStore.fromBytes(
      base64Decode(assertionResourceFixtures['resolved']!),
      'image/png',
      allowedListPem: assertionResourceAllowedLeaf,
    );
    expect(store, isNotNull);
    final manifest = store!.manifests[store.activeManifest]!;
    final result = ManifestViewDataMapper.mapValidation(
      manifest.validationStatus,
      isComputed: manifest.validationStatusComputed,
    );
    expect(result.isValid, enabled);
    expect(result.isNotVerified, !enabled);
  });
  test(
    'native and browser bind signed references, payloads and exact active asset',
    () async {
      await initRustLib();
      // Selects the native/WASM test build's opt-in SDK capability.
      // ignore: do_not_use_environment
      const enabled = bool.fromEnvironment('CLAIM_RESOURCE_BINDING');
      for (final fixture in assertionResourceFixtures.entries) {
        final bytes = base64Decode(fixture.value);
        final fingerprint = Uint8List.fromList(
          assertionResourceSha256[fixture.key]!,
        );
        final read = await readAssertionResources(
          fileBytes: bytes,
          format: 'image/png',
          expectedInputSha256: fingerprint,
          assertionLabel: 'org.example.resources',
          collectionPointer: '/items',
          bindingPointer: '/binding',
          allowedListPem: assertionResourceAllowedLeaf,
        );
        expect(
          read.resolution,
          enabled ? fixture.key : 'unsupported',
          reason: fixture.key,
        );
        expect(read.inputSha256, fingerprint);
        if (enabled && fixture.key == 'resolved') {
          expect(read.resources, [
            [1, 2, 3],
          ]);
          final assertion =
              jsonDecode(utf8.decode(read.assertionJson))
                  as Map<String, Object?>;
          final item =
              (assertion['items']! as List<Object?>).single!
                  as Map<String, Object?>;
          final binding = item['binding']! as Map<String, Object?>;
          final reference = binding['hashed_uri']! as Map<String, Object?>;
          expect(binding['manifest_label'], read.manifestLabel);
          expect(reference['hash'], isNot(assertionResourcePayloadSha256));
          final checks =
              (jsonDecode(utf8.decode(read.currentValidationJson))
                      as List<Object?>)
                  .cast<Map<String, Object?>>();
          expect(
            checks.any(
              // DDC rejects final callback parameters on this Flutter pin.
              // ignore: prefer_final_parameters
              (s) =>
                  s['code'] == 'assertion.dataHash.match' &&
                  s['kind'] == 'success',
            ),
            isTrue,
          );
        } else {
          expect(read.resources, isEmpty);
          expect(read.assertionJson, isEmpty);
        }
      }
    },
  );
}
