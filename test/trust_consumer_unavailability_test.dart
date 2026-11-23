import 'dart:convert';
import 'dart:typed_data';

import 'package:c2pa_view/c2pa_view.dart';
import 'package:c2pa_view/core/bridge/standalone_c2pa_backend.dart';
import 'package:c2pa_view/src/rust/frb_generated.dart' show RustLibApi;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../testfiles_app/lib/main.dart' as demo;

class _DetachedApi implements RustLibApi {
  final calls = <Invocation>[];
  @override
  dynamic noSuchMethod(final Invocation invocation) {
    calls.add(invocation);
    return Future<String?>.value(
      '{"validation_state":"valid","validation_results":{"activeManifest":{"success":[{"code":"assertion.dataHash.match"}]}}}',
    );
  }
}

void main() {
  final api = _DetachedApi();
  var assetReads = 0;
  const pem = '-----BEGIN CERTIFICATE-----\nfixture\n-----END CERTIFICATE-----';
  setUpAll(() {
    RustLib.dispose();
    RustLib.initMock(api: api);
    installC2paBackend(const StandaloneC2paBackend.strictTrust());
  });
  tearDownAll(RustLib.dispose);
  setUp(() {
    api.calls.clear();
    assetReads = 0;
    rootBundle.evict('assets/c2pa_test_data.dsv');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', (message) async {
          final key = utf8.decode(
            message!.buffer.asUint8List(
              message.offsetInBytes,
              message.lengthInBytes,
            ),
          );
          if (key == 'assets/c2pa_test_data.dsv')
            return ByteData.sublistView(
              Uint8List.fromList(utf8.encode('title|url|manifest|detail\n')),
            );
          if (key.startsWith('assets/detached_smoke/')) {
            assetReads++;
            return ByteData.sublistView(Uint8List.fromList([1, 2]));
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler('flutter/assets', null);
    rootBundle.evict('assets/c2pa_test_data.dsv');
  });

  testWidgets(
    'loaded trust reaches detached smoke action through the strict backend',
    (tester) async {
      final service = TrustListService(
        httpClient: MockClient((_) async => http.Response(pem, 200)),
      );
      expect(await service.initialize(), isTrue);
      await tester.pumpWidget(demo.MyApp(trustList: service));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Validate detached sidecar'));
      await tester.pumpAndSettle();
      expect(api.calls, hasLength(1));
      expect(
        api.calls.single.memberName.toString(),
        contains('DetachedManifestWithTrustValidation'),
      );
      expect(api.calls.single.namedArguments[#trustAnchorsPem], pem);
      expect(api.calls.single.namedArguments[#timestampTrustAnchorsPem], pem);
      expect(assetReads, 2);
      expect(find.textContaining('validation_state: valid'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'unavailable trust disables detached action before loading assets or bridge work',
    (tester) async {
      await tester.pumpWidget(demo.MyApp(trustList: TrustListService()));
      await tester.pumpAndSettle();
      final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Validate detached sidecar'),
      );
      expect(button.onPressed, isNull);
      expect(
        find.text(
          'Detached validation unavailable: trust lists could not be loaded.',
        ),
        findsOneWidget,
      );
      expect(api.calls, isEmpty);
      expect(assetReads, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'testfiles viewer renders unavailable trust instead of throwing during initState',
    (tester) async {
      final service = TrustListService();
      await tester.pumpWidget(
        MaterialApp(
          home: demo.ManifestViewerPage(
            testCase: demo.TestCase(
              title: 'fixture',
              imageUrl: 'https://must-not-fetch.invalid/image.jpg',
              manifestUrl: '',
              detailedManifestUrl: '',
            ),
            trustList: service,
          ),
        ),
      );
      await tester.pump();
      expect(
        find.textContaining('C2PA trust lists are unavailable'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
