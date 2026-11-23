import 'dart:typed_data';

import 'package:c2pa_view/core/bridge/standalone_c2pa_backend.dart';
import 'package:c2pa_view/src/rust/frb_generated.dart';
import 'package:flutter_test/flutter_test.dart';

class _CaptureApi implements RustLibApi {
  final calls = <Invocation>[];
  @override
  dynamic noSuchMethod(final Invocation invocation) {
    calls.add(invocation);
    if (invocation.memberName.toString().contains('Utf8')) {
      return Future<Uint8List?>.value();
    }
    return Future<String?>.value();
  }
}

void main() {
  final api = _CaptureApi();
  setUpAll(() {
    RustLib.dispose();
    RustLib.initMock(api: api);
  });
  tearDownAll(RustLib.dispose);
  setUp(api.calls.clear);

  test('default constructor preserves explicitly empty legacy input', () async {
    await const StandaloneC2paBackend().validateBytes(
      fileBytes: [1],
      format: 'image/jpeg',
      trustAnchorsPem: '',
    );
    expect(
      api.calls.single.memberName.toString(),
      contains('WithValidationUtf8'),
    );
  });

  test(
    'legacy mixed empty anchors and configured TSA remain accepted',
    () async {
      await const StandaloneC2paBackend().validateBytes(
        fileBytes: [1],
        format: 'image/jpeg',
        trustAnchorsPem: '',
        timestampTrustAnchorsPem: 'tsa',
      );
      expect(api.calls.single.namedArguments[#trustAnchorsPem], '');
      expect(api.calls.single.namedArguments[#timestampTrustAnchorsPem], 'tsa');
    },
  );

  test('strict configured purpose retains absent optional purposes', () async {
    await const StandaloneC2paBackend.strictTrust().validateBytes(
      fileBytes: [1],
      format: 'image/jpeg',
      allowedListPem: 'allow-list',
    );
    expect(api.calls.single.namedArguments[#allowedListPem], 'allow-list');
    expect(api.calls.single.namedArguments[#timestampTrustAnchorsPem], isNull);
  });
}
