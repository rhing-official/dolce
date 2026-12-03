import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:dolce/features/library/models/book.dart';
import 'package:dolce/features/library/models/shelf.dart';
import 'package:dolce/features/library/providers/library_provider.dart';

// 同期(syncAll)で同じファイルが二重登録されないことの回帰テスト
void main() {
  late Directory tmp;
  late Directory library;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dolce_sync_test');
    library = Directory('${tmp.path}/lib')..createSync();
    final support = Directory('${tmp.path}/support')..createSync();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (call) async => support.path);
    Hive.init('${tmp.path}/hive');
    if (!Hive.isAdapterRegistered(0)) Hive.registerAdapter(BookAdapter());
    if (!Hive.isAdapterRegistered(2)) Hive.registerAdapter(BookFormatAdapter());
    if (!Hive.isAdapterRegistered(5)) Hive.registerAdapter(ShelfAdapter());
    await Hive.openBox<Book>('books');
    await Hive.openBox<Shelf>('shelves');
    for (final n in ['1', '2', '3', '4']) {
      final archive = Archive()..addFile(ArchiveFile('p1.png', 1, [0]));
      File('${library.path}/$n.cbz')
          .writeAsBytesSync(ZipEncoder().encode(archive)!);
    }
    await Hive.box<Shelf>('shelves')
        .put('s1', Shelf(id: 's1', name: 'lib', folderPath: library.path));
  });

  tearDown(() async {
    await Hive.close();
    await tmp.delete(recursive: true);
  });

  test('syncAllを並行して何度呼んでも冊数が増えない', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(libraryProvider.notifier);
    await Future.wait([notifier.syncAll(), notifier.syncAll(), notifier.syncAll()]);
    await notifier.syncAll();
    expect(Hive.box<Book>('books').length, 4);
  });

  test('既に重複登録されたBookは進捗の進んだ1冊に畳まれる', () async {
    final box = Hive.box<Book>('books');
    for (var i = 0; i < 3; i++) {
      box.put(
          'd$i',
          Book()
            ..id = 'd$i'
            ..title = '1'
            ..filePath = '${library.path}/1.cbz'
            ..shelfId = 's1'
            ..addedAt = DateTime(2026, 1, 1 + i)
            ..format = BookFormat.cbz
            ..totalPages = 10
            ..lastPage = i == 1 ? 7 : 0
            ..isFinished = false);
    }
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await container.read(libraryProvider.notifier).syncAll();
    final books = box.values.toList();
    expect(books.length, 4);
    final one = books.where((b) => b.filePath.endsWith('/1.cbz')).toList();
    expect(one.length, 1);
    expect(one.single.lastPage, 7);
  });

  test('同期中にcancelSyncすると中止され、isSyncingとpendingが戻る', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(libraryProvider.notifier);
    final running = notifier.syncAll();
    notifier.cancelSync();
    final result = await running;
    expect(result.cancelled, isTrue);
    final state = container.read(libraryProvider);
    expect(state.isSyncing, isFalse);
    expect(state.pending, isEmpty);
    // 中止の後でも、再度の同期は最後まで走り、4冊が登録される
    final again = await notifier.syncAll();
    expect(again.cancelled, isFalse);
    expect(Hive.box<Book>('books').length, 4);
  });

  test('syncDirectoryは直下だけを確認し、追加・削除・中身の変更を検知する', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(libraryProvider.notifier);
    await notifier.syncAll();
    expect(Hive.box<Book>('books').length, 4);

    Uint8List cbz() => Uint8List.fromList(ZipEncoder()
        .encode(Archive()..addFile(ArchiveFile('p1.png', 3, [0, 1, 2])))!);
    Directory('${library.path}/sub').createSync();
    File('${library.path}/sub/5.cbz').writeAsBytesSync(cbz());
    File('${library.path}/6.cbz').writeAsBytesSync(cbz());
    File('${library.path}/1.cbz').deleteSync();
    File('${library.path}/2.cbz').writeAsBytesSync(cbz()); // 同名で中身が違う

    final r = await notifier.syncDirectory('s1', library.path);
    expect(r.added, 1); // 6.cbzだけ。sub配下は対象外
    expect(r.removed, 1); // 1.cbz
    expect(r.updated, 1); // 2.cbz
    final titles =
        Hive.box<Book>('books').values.map((b) => b.title).toSet();
    expect(titles, {'2', '3', '4', '6'});

    // 全体の同期では、sub配下も見つかる
    final all = await notifier.syncAll();
    expect(all.added, 1);
    expect(Hive.box<Book>('books').length, 5);
  });

  test('syncAllの間だけisSyncingがtrueになる（並行呼び出しでも1回）', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(libraryProvider.notifier);
    final states = <bool>[];
    container.listen(libraryProvider, (prev, next) {
      if (prev == null || prev.isSyncing != next.isSyncing) {
        states.add(next.isSyncing);
      }
    });
    // 初期化時の同期が走っている最中に、さらに2回呼んでも1つの同期を共有する
    await Future.wait([notifier.syncAll(), notifier.syncAll()]);
    await notifier.syncAll();
    expect(container.read(libraryProvider).isSyncing, isFalse);
    // true→falseの組が、同期の回数ぶんだけ並ぶ（途中で重複して切り替わらない）
    for (var i = 0; i + 1 < states.length; i += 2) {
      expect(states[i], isTrue);
      expect(states[i + 1], isFalse);
    }
  });
}
