import 'package:c2pa_view/domain/entities/manifest_store.dart';
import 'package:c2pa_view/domain/mappers/manifest_view_data_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'media scope never promotes absent reports and inspection never verifies',
    () {
      for (final scope in [
        'embeddedAsset',
        'detachedAsset',
        'manifestStore',
        'importedJson',
        'unknown',
      ]) {
        for (final status in <List<Map<String, Object?>>?>[
          null,
          [],
          [
            {'code': 'assertion.dataHash.mismatch'},
          ],
          [
            {'code': 'claimSignature.validated'},
          ],
        ]) {
          final store = ManifestStore.fromJson({
            'active_manifest': 'active',
            'validation_input_scope': scope,
            'manifests': {
              'active': {if (status != null) 'validation_status': status},
            },
          });
          final manifest = store.manifests['active']!;
          final result = ManifestViewDataMapper.mapValidation(
            manifest.validationStatus,
            isComputed: manifest.validationStatusComputed,
          );
          if (status != null &&
              status.isNotEmpty &&
              status.single['code'] == 'assertion.dataHash.mismatch') {
            expect(result.isInvalid, isTrue);
          } else {
            expect(result.isValid, isFalse);
            expect(result.isNotVerified, isTrue);
          }
        }
      }
    },
  );
  test('only complete current checks for this claim can verify media', () {
    final success = {
      'code': 'claimSignature.validated',
      'kind': 'success',
      'url': 'self#jumbf=/c2pa/active/c2pa.signature',
    };
    for (final scope in [
      'embeddedAsset',
      'detachedAsset',
      'importedJson',
      'manifestStore',
    ]) {
      for (final current in [
        null,
        <Object?>[],
        [success, null],
        [
          {...success, 'url': 'self#jumbf=/c2pa/other/c2pa.signature'},
        ],
        [success],
      ]) {
        final store = ManifestStore.fromJson({
          'active_manifest': 'active',
          'validation_input_scope': scope,
          'current_validation_status': current,
          'current_asset_bindings': const {
            'active': {
              'claim_label': 'active',
              'claim_path': ['active'],
              'assertion_label': 'c2pa.hash.data',
              'validation': 'passed',
            },
          },
          'manifests': const {
            'active': {'validation_status': []},
            'other': {'validation_status': []},
          },
        });
        final manifest = store.manifests['active']!;
        final result = ManifestViewDataMapper.mapValidation(
          manifest.validationStatus,
          isComputed: manifest.validationStatusComputed,
        );
        final media = scope == 'embeddedAsset' || scope == 'detachedAsset';
        final matched =
            current is List &&
            current.length == 1 &&
            identical(current.single, success);
        expect(result.isValid, media && matched);
        expect(result.isNotVerified, !media || !matched);
      }
    }
    final store = ManifestStore.fromJson({
      'active_manifest': 'active',
      'validation_input_scope': 'embeddedAsset',
      'current_validation_status': [
        success,
        const {
          'code': 'assertion.dataHash.mismatch',
          'kind': 'failure',
          'url': 'self#jumbf=/c2pa/active/c2pa.assertions/c2pa.hash.data',
        },
      ],
      'manifests': const {
        'active': {'validation_status': []},
      },
    });
    final manifest = store.manifests['active']!;
    expect(
      ManifestViewDataMapper.mapValidation(
        manifest.validationStatus,
        isComputed: manifest.validationStatusComputed,
      ).isInvalid,
      isTrue,
    );
  });
  test(
    'signature-only and unauthenticated update-owner checks stay neutral',
    () {
      const signature = {
        'code': 'claimSignature.validated',
        'kind': 'success',
        'url': 'self#jumbf=/c2pa/active/c2pa.signature',
      };
      const ownerSignature = {
        'code': 'claimSignature.validated',
        'kind': 'success',
        'url': 'self#jumbf=/c2pa/owner/c2pa.signature',
      };
      const direct = {
        'claim_label': 'active',
        'claim_path': ['active'],
        'assertion_label': 'c2pa.hash.data',
        'validation': 'passed',
      };
      const inherited = {
        'claim_label': 'owner',
        'claim_path': ['active', 'owner'],
        'assertion_label': 'c2pa.hash.data',
        'validation': 'passed',
      };
      for (final scope in ['embeddedAsset', 'detachedAsset', 'importedJson']) {
        for (final scenario in [
          (binding: null, statuses: [signature], valid: false),
          (
            binding: {...direct, 'validation': 'notChecked'},
            statuses: [signature],
            valid: false,
          ),
          (
            binding: {...direct, 'validation': 'failed'},
            statuses: [signature],
            valid: false,
          ),
          (binding: direct, statuses: [signature], valid: true),
          (binding: inherited, statuses: [signature], valid: false),
          (
            binding: inherited,
            statuses: [signature, ownerSignature],
            valid: true,
          ),
        ]) {
          final store = ManifestStore.fromJson({
            'active_manifest': 'active',
            'validation_input_scope': scope,
            'current_validation_status': scenario.statuses,
            'current_asset_bindings': {'active': scenario.binding},
            'manifests': const {
              'active': {'validation_status': []},
            },
          });
          final manifest = store.manifests['active']!;
          final result = ManifestViewDataMapper.mapValidation(
            manifest.validationStatus,
            isComputed: manifest.validationStatusComputed,
          );
          final expected = scenario.valid && scope != 'importedJson';
          expect(result.isValid, expected);
          expect(result.isNotVerified, !expected);
        }
      }
    },
  );
}
