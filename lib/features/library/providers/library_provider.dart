import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';
import 'package:uuid/uuid.dart';
import '../models/book.dart';
import '../models/shelf.dart';
import '../../../core/services/file_service.dart';
import '../../../core/services/thumbnail_service.dart';
import '../../../core/services/cbz_service.dart';
import '../../../core/utils/sort_utils.dart';
import '../../../core/utils/book_path_utils.dart';
import '../../../core/widgets/app_banner.dart';
import '../../../l10n/app_localizations.dart';
import '../../viewer/providers/viewer_provider.dart';

/// 同期で登録待ちの本（スケルトン表示に使う）
class PendingBook {
  final String shelfId;
  final ScannedFile file;
  const PendingBook(this.shelfId, this.file);
}

typedef SyncResult = ({int added, int updated, int removed, bool cancelled});

class LibraryState {
  final List<Book> books;
  final List<Shelf> shelves;
  // 本棚の追加（ディレクトリ選択〜登録）の最中
  final bool isLoading;
  // ファイルの同期（スキャン・サムネ生成）の最中
  final bool isSyncing;
  // 同期中、まだ登録されていない新規の本
  final List<PendingBook> pending;
  const LibraryState(
      {this.books = const [],
      this.shelves = const [],
      this.isLoading = false,
      this.isSyncing = false,
      this.pending = const []});
  LibraryState copyWith(
          {List<Book>? books,
          List<Shelf>? shelves,
          bool? isLoading,
          bool? isSyncing,
          List<PendingBook>? pending}) =>
      LibraryState(
          books: books ?? this.books,
          shelves: shelves ?? this.shelves,
          isLoading: isLoading ?? this.isLoading,
          isSyncing: isSyncing ?? this.isSyncing,
          pending: pending ?? this.pending);
}

class LibraryNotifier extends StateNotifier<LibraryState> {
  final Ref ref;
  LibraryNotifier(this.ref) : super(const LibraryState()) {
    _init();
  }
  final _fileService = FileService();
  final _thumbnailService = ThumbnailService();
  final _cbzService = CbzService();
  final _uuid = const Uuid();

  // 全本棚の同期を、起動後に1度でも完了させたか
  bool _didFullSync = false;

  void _init() async {
    await _load();
    _thumbsShrunk = await _thumbnailService.isShrinkDone();
    // 本棚画面が開けば、その階層の確認（syncDirectory）が先に走る。
    // 開かれなかった場合のために、少し待ってから全体の同期を始める
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (mounted && _syncing == null && !_didFullSync) await syncAll();
  }

  Future<void> _load() async {
    if (!Hive.isBoxOpen('books') || !Hive.isBoxOpen('shelves')) return;
    final books = Hive.box<Book>('books').values.toList();
    final shelves = Hive.box<Shelf>('shelves').values.toList();
    books.sort((a, b) => SortUtils.compareNatural(a.title, b.title));
    shelves.sort((a, b) => SortUtils.compareNatural(a.name, b.name));
    state = state.copyWith(
        books: books, shelves: shelves, pending: _pending.values.toList());
  }

  // 登録待ちの本（filePath → 本）。同期ごとに作り直す
  final _pending = <String, PendingBook>{};
  DateTime _lastPublish = DateTime.fromMillisecondsSinceEpoch(0);

  // 登録のたびに全件を読み直すと重いため、一定間隔でだけ一覧へ反映する
  Future<void> _publishThrottled() async {
    final now = DateTime.now();
    if (now.difference(_lastPublish) < _kPublishInterval) return;
    _lastPublish = now;
    await _load();
  }

  // 実行中の同期を中止するための合図。同期中だけ非nullになる
  Completer<void>? _cancel;
  bool get _cancelled => _cancel?.isCompleted ?? false;

  /// 実行中の同期を中止する。登録済みの本はそのまま残る
  void cancelSync() {
    final c = _cancel;
    if (c != null && !c.isCompleted) {
      debugPrint('[Sync] 中止が要求されました');
      c.complete();
    }
  }

  // 1つの処理を、中止要求またはタイムアウトで打ち切る。打ち切り・失敗時はnull。
  // 止まったファイル1つで同期全体が終わらなくなるのを防ぐ
  Future<T?> _guard<T>(Future<T> work, {Duration? timeout}) {
    var w = work;
    if (timeout != null) {
      w = work.timeout(timeout,
          onTimeout: () => throw TimeoutException('同期の1件がタイムアウト'));
    }
    final c = _cancel;
    return Future.any<T?>([
      w.then<T?>((v) => v),
      if (c != null) c.future.then<T?>((_) => null),
    ]).catchError((Object e) {
      debugPrint('[Sync] 処理を打ち切り: $e');
      return null;
    });
  }

  // 起動時・F5・本棚追加などから並行して呼ばれても、同じファイルが二重に
  // 登録されないよう、実行中なら同じ結果を共有する
  Future<SyncResult>? _syncing;

  bool _syncingIsFull = false;

  /// 全本棚を再帰で走査して同期する
  Future<SyncResult> syncAll() {
    final running = _syncing;
    if (running != null) {
      if (_syncingIsFull) return running;
      // 階層だけの確認が走っている間は、その終了を待ってから全体を走らせる
      return running.then((_) => syncAll());
    }
    return _start(full: true, impl: () => _syncImpl());
  }

  /// 本棚[shelfId]の[dirPath]直下だけを確認して同期する（本が全て有るか、
  /// 中身が変わっていないか）。開いている階層を素早く確定させるために使う。
  /// 何かの同期が既に走っている間は、その同期に任せる。
  /// 起動後にまだ全体の同期をしていなければ、確認の後に続けて全体を同期する
  Future<SyncResult> syncDirectory(String shelfId, String dirPath) {
    final running = _syncing;
    if (running != null) return running;
    final future = _start(
        full: false, impl: () => _syncImpl(onlyShelfId: shelfId, dirPath: dirPath));
    return future.then((r) async {
      if (mounted && !r.cancelled && !_didFullSync && _syncing == null) {
        await syncAll();
      }
      return r;
    });
  }

  Future<SyncResult> _start(
      {required bool full, required Future<SyncResult> Function() impl}) {
    state = state.copyWith(isSyncing: true);
    _cancel = Completer<void>();
    _syncingIsFull = full;
    final future = impl();
    _syncing = future;
    return future.whenComplete(() {
      _syncing = null;
      _cancel = null;
      _pending.clear();
      if (mounted) state = state.copyWith(isSyncing: false, pending: const []);
    });
  }

  // 同じfilePathで重複登録されたBookを1冊に畳む（過去の並行同期で生じた重複の修復）。
  // 残すのは読書進捗が最も進んでいる1冊。戻り値は残したBook
  Future<Book> _dedupeGroup(Box<Book> bookBox, List<Book> group) async {
    group.sort((a, b) {
      if (a.isFinished != b.isFinished) return a.isFinished ? -1 : 1;
      if (a.lastPage != b.lastPage) return b.lastPage.compareTo(a.lastPage);
      return a.addedAt.compareTo(b.addedAt);
    });
    final keep = group.first;
    for (final dup in group.skip(1)) {
      final thumb = dup.thumbnailPath;
      if (thumb != null && thumb != keep.thumbnailPath) {
        try {
          final f = File(thumb);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      await bookBox.delete(dup.id);
      debugPrint('[Sync] 重複を削除: ${dup.filePath}');
    }
    return keep;
  }

  bool _thumbsShrunk = false;

  // 新規ファイルのサムネ生成・ComicInfo読み取りの同時実行数
  static const _kSyncConcurrency = 4;
  // 追加中に一覧へ段階反映する間隔
  static const _kPublishInterval = Duration(milliseconds: 500);
  // 1冊のサムネ生成・ComicInfo読み取りの上限時間。超えたらその処理は諦める
  static const _kPerBookTimeout = Duration(seconds: 30);

  // [onlyShelfId]と[dirPath]を渡すと、その本棚のその階層の直下だけを同期する
  Future<SyncResult> _syncImpl({String? onlyShelfId, String? dirPath}) async {
    final full = dirPath == null;
    debugPrint('[Sync] ${full ? 'syncAll' : 'syncDirectory'}開始');
    if (!Hive.isBoxOpen('books')) {
      debugPrint('[Sync] booksボックスが開いていないため中断');
      return (added: 0, updated: 0, removed: 0, cancelled: false);
    }
    final bookBox = Hive.box<Book>('books');
    final shelfBox = Hive.box<Shelf>('shelves');
    var added = 0;
    var updated = 0;
    var removed = 0;

    // 全Bookを1回だけ走査して shelfId → filePath → Book一覧 にまとめる
    // （本棚ごと・新規1冊ごとに全件を走査するとO(N²)になるため）
    final byShelf = <String, Map<String, List<Book>>>{};
    for (final b in bookBox.values) {
      byShelf
          .putIfAbsent(b.shelfId, () => {})
          .putIfAbsent(b.filePath, () => [])
          .add(b);
    }

    _pending.clear();
    final shelves = shelfBox.values
        .where((s) => onlyShelfId == null || s.id == onlyShelfId)
        .toList();
    for (final shelf in shelves) {
      if (_cancelled) break;
      try {
        final actualFiles = await _guard(dirPath == null
            ? _fileService.scanFolder(shelf.folderPath)
            : _fileService.scanDirectory(shelf.folderPath, dirPath));
        if (actualFiles == null) continue;
        final actualPaths = actualFiles.map((f) => f.path).toSet();
        final allGroups = byShelf.putIfAbsent(shelf.id, () => {});
        // 階層だけの同期では、その階層直下の本だけを、登録済みとして突き合わせる
        final groups = dirPath == null
            ? allGroups
            : {
                for (final e in allGroups.entries)
                  if (e.value.any((b) => bookIsAtFolder(b, dirPath)))
                    e.key: e.value
              };
        // 重複登録の修復と、filePath → Book の引き当て表を作る
        final dbBooksByPath = <String, Book>{};
        for (final entry in groups.entries) {
          dbBooksByPath[entry.key] = entry.value.length > 1
              ? await _dedupeGroup(bookBox, entry.value)
              : entry.value.first;
        }
        debugPrint(
            '[Sync] 本棚「${shelf.name}」: ディレクトリ内${actualFiles.length}件 / DB登録${dbBooksByPath.length}件');

        // 削除の検知は、走査の結果だけで決まる。サムネ生成などの重い処理を
        // 待たずに、ここで先に反映する
        var removedHere = 0;
        for (final key in dbBooksByPath.keys.toList()) {
          if (!actualPaths.contains(key)) {
            await bookBox.delete(dbBooksByPath.remove(key)!.id);
            removedHere++;
            debugPrint('[Sync] 削除: $key');
          }
        }
        if (removedHere > 0) {
          removed += removedHere;
          await _load();
        }

        final newEntries = <ScannedFile>[];
        for (final entry in actualFiles) {
          final existing = dbBooksByPath[entry.path];
          if (existing == null) {
            newEntries.add(entry);
          } else if (existing.fileSize == null &&
              existing.fileModifiedAt == null) {
            // アップデート直後等でまだ基準値を記録していない既存本。
            // 中身の再読込はせず、今回の値を基準として記録するだけにする
            // （既存蔵書を一斉に再処理してしまわないため）
            existing.fileSize = entry.size;
            existing.fileModifiedAt = entry.modified;
            await existing.save();
          } else if ((entry.size != null && entry.size != existing.fileSize) ||
              (entry.modified != null &&
                  entry.modified != existing.fileModifiedAt)) {
            // ファイル名・パスは変わらないまま中身だけ差し替わったケース
            // （ComicInfo.xmlの追加・更新等）を検知し、派生データを再生成する
            if (existing.format == BookFormat.cbz) {
              existing.number =
                  await _cbzService.readComicInfoNumber(entry.path);
            }
            final oldThumb = existing.thumbnailPath;
            if (oldThumb != null) {
              try {
                final thumbFile = File(oldThumb);
                if (await thumbFile.exists()) await thumbFile.delete();
              } catch (_) {}
            }
            existing.thumbnailPath = await _guard<String?>(
                _thumbnailService.generateThumbnail(
                    entry.path, existing.id, entry.ext),
                timeout: _kPerBookTimeout);
            if (_cancelled) break;
            existing.fileSize = entry.size;
            existing.fileModifiedAt = entry.modified;
            await existing.save();
            updated++;
            debugPrint('[Sync] 更新: ${entry.path}');
          }
        }

        // 登録待ちとして、一覧にスケルトンで見せる
        for (final e in newEntries) {
          _pending[e.path] = PendingBook(shelf.id, e);
        }
        _lastPublish = DateTime.now();
        if (newEntries.isNotEmpty) await _load();

        // 新規ファイルは数本ずつ並行して処理する。登録するパスは着手時点で
        // dbBooksByPathに予約するため、同じファイルが二重に登録されることは無い
        var next = 0;
        Future<void> worker() async {
          while (next < newEntries.length && !_cancelled) {
            final entry = newEntries[next++];
            if (dbBooksByPath.containsKey(entry.path)) {
              _pending.remove(entry.path);
              continue;
            }
            final bId = _uuid.v4();
            final format = switch (entry.ext) {
              'pdf' => BookFormat.pdf,
              'epub' => BookFormat.epub,
              _ => BookFormat.cbz,
            };
            final book = Book()
              ..id = bId
              ..title = entry.name
              ..filePath = entry.path
              ..relPath = entry.relPath
              ..shelfId = shelf.id
              ..addedAt = DateTime.now()
              ..format = format
              ..totalPages = 0
              ..lastPage = 0
              ..isFinished = false
              ..fileSize = entry.size
              ..fileModifiedAt = entry.modified;
            dbBooksByPath[entry.path] = book;
            // 止まったファイルは、サムネ無しで登録して次へ進む
            book.thumbnailPath = await _guard<String?>(
                _thumbnailService.generateThumbnail(
                    entry.path, bId, entry.ext),
                timeout: _kPerBookTimeout);
            if (format == BookFormat.cbz && !_cancelled) {
              book.number = await _guard<double?>(
                  _cbzService.readComicInfoNumber(entry.path),
                  timeout: _kPerBookTimeout);
            }
            if (_cancelled) {
              dbBooksByPath.remove(entry.path);
              break;
            }
            await bookBox.put(bId, book);
            _pending.remove(entry.path);
            added++;
            debugPrint('[Sync] 追加: ${entry.path}');
            await _publishThrottled();
          }
        }

        await Future.wait(List.generate(_kSyncConcurrency, (_) => worker()));

        // 過去バージョンで元解像度のまま保存された大きなサムネを、起動後の
        // 最初の同期で一度だけ縮小する
        if (_cancelled) {
          _pending.clear();
          continue;
        }
        if (full && !_thumbsShrunk) {
          final paths = [
            for (final b in dbBooksByPath.values)
              if (b.thumbnailPath != null) b.thumbnailPath!
          ];
          var i = 0;
          Future<void> shrinkWorker() async {
            while (i < paths.length && !_cancelled) {
              await _guard(_thumbnailService.shrinkIfLarge(paths[i++]),
                  timeout: _kPerBookTimeout);
            }
          }

          await Future.wait(
              List.generate(_kSyncConcurrency, (_) => shrinkWorker()));
        }

      } catch (e, st) {
        // 1つの本棚の同期に失敗しても、他の本棚の同期と再読み込みは継続する
        debugPrint('[Sync] 本棚「${shelf.name}」の同期エラー: $e\n$st');
      }
    }
    final cancelled = _cancelled;
    if (!cancelled && full) {
      _didFullSync = true;
      if (!_thumbsShrunk) {
        _thumbsShrunk = true;
        await _thumbnailService.markShrinkDone();
      }
    }
    _pending.clear();
    await _load();
    debugPrint(
        '[Sync] ${full ? 'syncAll' : 'syncDirectory'}${cancelled ? '中止' : '完了'}: 追加$added件 / 更新$updated件 / 削除$removed件');
    return (added: added, updated: updated, removed: removed, cancelled: cancelled);
  }

  // 読書履歴（どこまで読んだか）のみを保存する。いつ読んだかの日時は記録しない
  Future<void> updateReadProgress(String bookId, int lastPage, bool isFinished,
      {int? totalPages}) async {
    final book = Hive.box<Book>('books').get(bookId);
    if (book == null) return;
    final totalPagesChanged =
        totalPages != null && book.totalPages != totalPages;
    if (book.lastPage == lastPage &&
        book.isFinished == isFinished &&
        !totalPagesChanged) return;
    book.lastPage = lastPage;
    book.isFinished = isFinished;
    if (totalPagesChanged) book.totalPages = totalPages;
    await book.save();
    // ページをめくるたびにlibraryProviderの全watcher（全タブ・全ディレクトリ
    // カード）を再ビルドすると非常に重いため、通知はめくり操作が落ち着いてから
    // 1回にまとめる（Book自体は上で更新済みなので、再ビルドまで表示が少し
    // 遅れるだけ）
    _progressNotifyTimer?.cancel();
    _progressNotifyTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted) state = state.copyWith(books: List.of(state.books));
    });
  }

  Timer? _progressNotifyTimer;

  @override
  void dispose() {
    _progressNotifyTimer?.cancel();
    super.dispose();
  }

  Future<void> toggleBookFavorite(Book book) async {
    book.isFavorite = !book.isFavorite;
    await book.save();
    _load();
  }

  Future<void> toggleShelfFavorite(Shelf shelf) async {
    shelf.isFavorite = !shelf.isFavorite;
    await shelf.save();
    _load();
  }

  // ファイル削除に成功した場合のみHiveの書籍レコードも削除する。失敗時に
  // レコードだけ消してしまうと、次回のsyncAllでファイルが再スキャンされ
  // 読書進捗を失った新規書籍として復活してしまう
  Future<bool> removeBook(String id) async {
    final book = Hive.box<Book>('books').get(id);
    if (book == null) return true;
    // ビューアがファイルハンドルを開いたままだと（本を開いたタブを閉じた後も
    // ViewerNotifierはautoDisposeではないため生き続ける）、Windows等で
    // 削除がファイル使用中エラーになるため、削除前に明示的に破棄する
    ref.invalidate(viewerProvider(id));
    final success = await _fileService.moveToTrash(book.filePath);
    if (success) {
      final thumbPath = book.thumbnailPath;
      if (thumbPath != null) {
        try {
          final thumb = File(thumbPath);
          if (await thumb.exists()) await thumb.delete();
        } catch (_) {}
      }
      await Hive.box<Book>('books').delete(id);
    }
    _load();
    return success;
  }

  Future<void> removeShelf(String id) async {
    await Hive.box<Shelf>('shelves').delete(id);
    _load();
  }

  Future<void> toggleFolderFavorite(
      String shelfId, String folderPath, bool favorite) async {
    final shelf = Hive.box<Shelf>('shelves').get(shelfId);
    if (shelf != null) {
      final favs = List<String>.from(shelf.favoriteFolders);
      if (favorite) {
        if (!favs.contains(folderPath)) favs.add(folderPath);
      } else {
        favs.remove(folderPath);
      }
      shelf.favoriteFolders = favs;
      await shelf.save();
    }
    _load();
  }

  Future<bool> removeFolder(String shelfId, String folderPath) async {
    final bookBox = Hive.box<Book>('books');
    final books = bookBox.values
        .where((b) => b.shelfId == shelfId && bookIsWithinFolder(b, folderPath))
        .toList();
    var allSucceeded = true;
    for (var b in books) {
      if (!await removeBook(b.id)) allSucceeded = false;
    }
    _load();
    return allSucceeded;
  }

  Future<void> addShelf(BuildContext context) async {
    if (state.isLoading) return;
    state = state.copyWith(isLoading: true);
    try {
      final picked = await _fileService.pickFolder();
      if (picked == null) {
        if (context.mounted) {
          showAppBanner(
              context, AppLocalizations.of(context)!.shelfPickCancelledBanner);
        }
        return;
      }
      final shelfId = _fileService.generateShelfId(picked.path);
      final shelf =
          Shelf(id: shelfId, name: picked.name, folderPath: picked.path);
      await Hive.box<Shelf>('shelves').put(shelfId, shelf);
      await syncAll();

      if (context.mounted) {
        showAppBanner(
            context, AppLocalizations.of(context)!.shelfAddedBanner(shelf.name));
      }
    } catch (e) {
      if (context.mounted) {
        showAppBanner(
            context, AppLocalizations.of(context)!.errorOccurredBanner('$e'),
            duration: const Duration(seconds: 6));
      }
    } finally {
      state = state.copyWith(isLoading: false);
    }
  }
}

final libraryProvider = StateNotifierProvider<LibraryNotifier, LibraryState>(
    (ref) => LibraryNotifier(ref));
