import 'package:flutter_test/flutter_test.dart';
import 'package:dolce/core/widgets/mobile_nav_popup.dart';

void main() {
  test('全部が収まる幅なら全個数、収まらなければハンバーガー1個分を引く', () {
    expect(mobileNavVisibleLimit(48 * 10, 10), 10);
    expect(mobileNavVisibleLimit(48 * 7 + 20, 10), 6);
    expect(mobileNavVisibleLimit(48 * 6, 10), 5);
  });

  test('極端に狭い幅でも負にならない', () {
    expect(mobileNavVisibleLimit(40, 10), 0);
    expect(mobileNavVisibleLimit(48, 10), 0);
    expect(mobileNavVisibleLimit(96, 10), 1);
    expect(mobileNavVisibleLimit(0, 10), 0);
  });
}
