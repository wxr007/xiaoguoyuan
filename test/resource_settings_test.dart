import 'package:duanju_app/resource_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('filterHlsAds defaults to true for legacy settings', () {
    final restored = ResourceSettings.fromJson(const {
      'proxyMode': 'auto',
      'downloadConcurrency': 2,
    });
    expect(restored.filterHlsAds, isTrue);

    final disabled = ResourceSettings.fromJson(const {
      'filterHlsAds': false,
    });
    expect(disabled.filterHlsAds, isFalse);

    final saved = disabled.copyWith(filterHlsAds: true).toJson();
    expect(saved['filterHlsAds'], isTrue);
  });
}
