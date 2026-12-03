import 'package:flutter_test/flutter_test.dart';
import 'package:dolce/features/viewer/views/viewer_screen.dart';

void main() {
  test('速く弾いたら位置によらずその向きで確定する', () {
    expect(resolveMenuSettle(0.1, -500), isTrue); // 上へ弾く=出す
    expect(resolveMenuSettle(0.9, 500), isFalse); // 下へ弾く=隠す
  });

  test('遅い時は、位置が半分を超えているかで決まる', () {
    expect(resolveMenuSettle(0.51, 0), isTrue);
    expect(resolveMenuSettle(0.5, 0), isFalse);
    expect(resolveMenuSettle(0.2, -10), isFalse);
    expect(resolveMenuSettle(0.8, 10), isTrue);
  });
}
