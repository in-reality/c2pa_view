import 'dart:typed_data';

import 'package:c2pa_view/c2pa_view.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lib/main.dart';

class _Picker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileLoading,
    bool? allowCompression = true,
    bool allowMultiple = false,
    bool? withData = false,
    int compressionQuality = 30,
    bool? withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async => FilePickerResult([
    PlatformFile(name: 'fixture.jpg', size: 1, bytes: Uint8List.fromList([1])),
  ]);
}

void main() {
  testWidgets(
    'offline example selects a file and renders trust unavailability without verification',
    (tester) async {
      FilePicker.platform = _Picker();
      await tester.pumpWidget(
        C2paExampleApp(
          trustList: TrustListService(),
          trustListError: 'Trust lists unavailable',
        ),
      );
      await tester.tap(find.text('Select file'));
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Verification unavailable: trust lists could not be loaded.'),
        findsOneWidget,
      );
      expect(find.text('No C2PA manifest found in this file.'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
