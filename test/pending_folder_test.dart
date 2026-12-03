import 'package:flutter_test/flutter_test.dart';
import 'package:dolce/core/services/file_service.dart';
import 'package:dolce/core/utils/book_path_utils.dart';

ScannedFile f(String path) => ScannedFile(
    path: path, name: path.split('/').last.split('.').first, ext: 'cbz');

void main() {
  test('pendingChildFolder: 直下はnull、配下は直下のディレクトリを返す', () {
    expect(pendingChildFolder(f('/lib/a.cbz'), '/lib'), isNull);
    expect(pendingChildFolder(f('/lib/s/a.cbz'), '/lib'), '/lib/s');
    expect(pendingChildFolder(f('/lib/s/t/a.cbz'), '/lib'), '/lib/s');
    expect(pendingChildFolder(f('/lib/s/t/a.cbz'), '/lib/s'), '/lib/s/t');
    expect(pendingChildFolder(f('/other/a.cbz'), '/lib'), isNull);
    expect(pendingChildFolder(f('/lib2/s/a.cbz'), '/lib'), isNull);
  });

  test('scannedFileIsAtFolder: 直下のみtrue', () {
    expect(scannedFileIsAtFolder(f('/lib/a.cbz'), '/lib'), isTrue);
    expect(scannedFileIsAtFolder(f('/lib/s/a.cbz'), '/lib'), isFalse);
  });
}
