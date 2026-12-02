import 'dart:typed_data';

import 'package:c2pa_view/core/bridge/standalone_c2pa_backend.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const backend = StandaloneC2paBackend.strictTrust();
  test(
    'strict validation rejects omitted material before bridge dispatch',
    () async {
      await expectLater(
        backend.validateBytes(fileBytes: [1], format: 'image/jpeg'),
        throwsArgumentError,
      );
      await expectLater(
        backend.validatePath(path: 'unused.jpg'),
        throwsArgumentError,
      );
      await expectLater(
        backend.validateDetached(
          manifestBytes: [1],
          assetBytes: [2],
          assetFormat: 'image/jpeg',
        ),
        throwsArgumentError,
      );
    },
  );
  for (final empty in ['', '   ']) {
    for (final values in [
      (empty, 'tsa', null),
      ('anchors', empty, null),
      ('anchors', null, empty),
    ]) {
      test('strict mixed inputs reject each empty purpose: $values', () async {
        await expectLater(
          backend.readEmbeddedResource(
            fileBytes: Uint8List(1),
            format: 'image/jpeg',
            expectedInputSha256: Uint8List(32),
            manifestLabel: 'fixture',
            identifier: 'fixture',
            expectedPayloadSha256: Uint8List(32),
            trustAnchorsPem: values.$1,
            timestampTrustAnchorsPem: values.$2,
            allowedListPem: values.$3,
          ),
          throwsArgumentError,
        );

        await expectLater(
          backend.validateBytes(
            fileBytes: [1],
            format: 'image/jpeg',
            trustAnchorsPem: values.$1,
            timestampTrustAnchorsPem: values.$2,
            allowedListPem: values.$3,
          ),
          throwsArgumentError,
        );
        await expectLater(
          backend.validatePath(
            path: 'unused.jpg',
            trustAnchorsPem: values.$1,
            timestampTrustAnchorsPem: values.$2,
            allowedListPem: values.$3,
          ),
          throwsArgumentError,
        );
        await expectLater(
          backend.validateDetached(
            manifestBytes: [1],
            assetBytes: [2],
            assetFormat: 'image/jpeg',
            trustAnchorsPem: values.$1,
            timestampTrustAnchorsPem: values.$2,
            allowedListPem: values.$3,
          ),
          throwsArgumentError,
        );
      });
    }
    test(
      'explicit empty trust cannot downgrade byte validation: "$empty"',
      () async {
        await expectLater(
          backend.validateBytes(
            fileBytes: [1],
            format: 'image/jpeg',
            trustAnchorsPem: empty,
          ),
          throwsArgumentError,
        );
      },
    );
    test(
      'explicit empty trust cannot downgrade path validation: "$empty"',
      () async {
        await expectLater(
          backend.validatePath(path: 'unused.jpg', trustAnchorsPem: empty),
          throwsArgumentError,
        );
      },
    );
    test(
      'explicit empty trust cannot downgrade detached validation: "$empty"',
      () async {
        await expectLater(
          backend.validateDetached(
            manifestBytes: [1],
            assetBytes: [2],
            assetFormat: 'image/jpeg',
            allowedListPem: empty,
          ),
          throwsArgumentError,
        );
      },
    );
  }
}
