import 'package:flutter_test/flutter_test.dart';
import 'package:ScanServe/src/app/components/menu_upload_modal.dart';

void main() {
  test('menuUploadCounts counts categories and items', () {
    expect(menuUploadCounts(null), (categories: 0, items: 0));
    expect(
      menuUploadCounts({
        'categories': [
          {'name': 'A', 'items': [{}, {}]},
          {'name': 'B'},
          {'name': 'C', 'items': [{}]},
        ]
      }),
      (categories: 3, items: 3),
    );
  });

  test('menuUploadItemBody matches the website per menu type', () {
    final item = {'name': 'Tea', 'price': '20', 'description': 'hot'};
    expect(menuUploadItemBody('global-menu', item, 'c1'), {
      'name': 'Tea',
      'basePrice': 20,
      'categories': ['c1'],
      'description': 'hot',
    });
    expect(menuUploadItemBody('global-menu', {'name': 'X'}, null), {
      'name': 'X',
      'basePrice': 0,
      'categories': [],
      'description': '',
    });
    expect(menuUploadItemBody('branch-menu', {'name': 'X', 'price': 12.5}, 'c2'), {
      'name': 'X',
      'basePrice': 12.5,
      'category': 'c2',
      'description': '',
    });
  });
}
