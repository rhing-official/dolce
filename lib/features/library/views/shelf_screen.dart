import '../../../core/theme/block_thumb_card.dart';
import '../../../core/widgets/app_banner.dart';
import '../../../core/utils/thumb_image.dart';
import '../../../core/widgets/skeleton.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import '../providers/library_provider.dart';
import '../models/book.dart';
import '../widgets/read_progress_bar.dart';
import '../../../core/providers/tab_provider.dart';
import '../../../core/providers/selection_provider.dart';
import '../../../core/utils/sort_utils.dart';
import '../../../core/utils/book_path_utils.dart';
import '../../../l10n/app_localizations.dart';

class ShelfScreen extends ConsumerStatefulWidget {
  final String shelfId;
  final bool isActive;
  const ShelfScreen({super.key, required this.shelfId, this.isActive = true});
  @override
  ConsumerState<ShelfScreen> createState() => _ShelfScreenState();
}

class _ShelfScreenState extends ConsumerState<ShelfScreen> {
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();

  // 矢印キーによる「現在の注目項目」インデックス。フォーカスは個々の
  // カード(InkWell)には渡さず(descendantsAreFocusable: false)、この
  // インデックスだけで移動先をハイライト表示する。カードにフォーカスを
  // 渡す既定のFlutterのDirectionalFocusIntentに任せると、フォーカスが
  // 乗ったカードのTooltipやホバー時のチェックボックス表示など、
  // 矢印キーでの連続移動を妨げる副作用が起きるため
  int? _highlightIndex;
  int _columns = 1;
  // 項目ごとのキー。並びが変わっても、同じ項目には同じキーが付くよう、IDで引く
  final Map<String, GlobalKey> _itemKeys = {};
  List<String> _currentIds = const [];
  // 前回のbuildで並んでいた項目のID。今回新しく現れた項目だけ、出現アニメーションを付ける
  Set<String>? _knownIds;
  String? _lastPath;

  void _moveHighlight(int length, int delta) {
    if (length == 0) return;
    setState(() {
      _highlightIndex = _highlightIndex == null
          ? 0
          : (_highlightIndex! + delta).clamp(0, length - 1);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final i = _highlightIndex;
      final ctx = i == null || i >= _currentIds.length
          ? null
          : _itemKeys[_currentIds[i]]?.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx,
            alignment: 0.5, duration: const Duration(milliseconds: 150));
      }
    });
  }

  // フォーカスはタブがアクティブになった時と画面内クリック時のみ取得する。
  // buildのたびにrequestFocusすると、サイドバーの検索欄など他所にフォーカスが
  // ある状態でも、無関係な再ビルドのたびにフォーカスを奪ってしまう
  @override
  void initState() {
    super.initState();
    if (widget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
    }
  }

  @override
  void didUpdateWidget(covariant ShelfScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      _focusNode.requestFocus();
      if (_lastPath != null) _requestDirectorySync(_lastPath!);
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _requestDirectorySync(String path) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(libraryProvider.notifier).syncDirectory(widget.shelfId, path);
    });
  }

  void _scrollByPage(bool up) {
    final amount = _scrollController.position.viewportDimension * 0.8;
    final target = _scrollController.offset + (up ? -amount : amount);
    _scrollController.animateTo(
        target.clamp(0, _scrollController.position.maxScrollExtent),
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(libraryProvider);
    final tab =
        ref.watch(tabProvider).tabs[ref.watch(tabProvider).currentIndex];
    final shelf = state.shelves.firstWhere((s) => s.id == widget.shelfId,
        orElse: () => state.shelves.first);
    final currentPath = tab.path ?? shelfRootPath(shelf);
    final shelfBooks = state.books.where((b) => b.shelfId == widget.shelfId);
    final currentBooks = shelfBooks
        .where((b) => bookIsAtFolder(b, currentPath))
        .toList();
    SortUtils.sortBooks(currentBooks);
    final subFolders = shelfBooks
        .map((b) => immediateChildFolder(b, currentPath))
        .whereType<String>()
        .toSet()
        .toList()
      ..sort((a, b) =>
          SortUtils.compareNatural(folderDisplayName(a), folderDisplayName(b)));

    final allIds = [...subFolders, ...currentBooks.map((b) => b.id)];
    _currentIds = allIds;
    // 同期中でまだ登録されていない本。入るディレクトリと並び位置はパスから
    // 分かるので、その位置にスケルトンを置く（登録済みの本は含まれない）
    final pendingHere = state.isSyncing
        ? state.pending.where((pb) => pb.shelfId == widget.shelfId).toList()
        : const <PendingBook>[];
    final pendingFolders = {
      for (final pb in pendingHere)
        if (pendingChildFolder(pb.file, currentPath) case final f?) f
    }..removeAll(subFolders);
    final pendingBooks = pendingHere
        .where((pb) => scannedFileIsAtFolder(pb.file, currentPath))
        .map((pb) => pb.file.name)
        .toList()
      ..sort(SortUtils.compareNatural);
    // 表示順の並び。値は実体の項目の添字（allIds内）で、nullはスケルトン
    final displayFolders = <({String name, int? real})>[
      for (var i = 0; i < subFolders.length; i++)
        (name: folderDisplayName(subFolders[i]), real: i),
      for (final f in pendingFolders) (name: folderDisplayName(f), real: null),
    ]..sort((a, b) => SortUtils.compareNatural(a.name, b.name));
    final displayBooks = <({String name, int? real})>[
      for (var i = 0; i < currentBooks.length; i++)
        (name: currentBooks[i].title, real: subFolders.length + i),
    ];
    for (final name in pendingBooks) {
      final at = displayBooks
          .indexWhere((e) => SortUtils.compareNatural(e.name, name) > 0);
      displayBooks.insert(
          at < 0 ? displayBooks.length : at, (name: name, real: null));
    }
    final displayReal = [
      ...displayFolders.map((e) => e.real),
      ...displayBooks.map((e) => e.real),
    ];

    if (_lastPath != currentPath) {
      _lastPath = currentPath;
      _highlightIndex = null;
      _itemKeys.clear();
      _knownIds = null;
      // 開いた階層を、先に素早く確認して確定させる
      if (widget.isActive) _requestDirectorySync(currentPath);
    }
    final known = _knownIds;
    final newIds = known == null
        ? const <String>{}
        : allIds.where((id) => !known.contains(id)).toSet();
    _knownIds = allIds.toSet();

    void activateHighlighted() {
      final idx = _highlightIndex;
      if (idx == null || idx >= allIds.length) return;
      if (idx < subFolders.length) {
        final path = subFolders[idx];
        final fName = p.basename(path);
        ref.read(tabProvider.notifier).navigateTo(widget.shelfId,
            path: path, title: fName, segments: [...tab.segments, fName]);
      } else {
        final book = currentBooks[idx - subFolders.length];
        ref.read(tabProvider.notifier).openBook(book.id, book.title, false,
            segments: [...tab.segments, book.title]);
      }
    }

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      descendantsAreFocusable: false,
      onKeyEvent: (node, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        final isCtrl = HardwareKeyboard.instance.isControlPressed;

        if (isCtrl && key == LogicalKeyboardKey.arrowUp) {
          _scrollController.jumpTo(0);
          return KeyEventResult.handled;
        }
        if (isCtrl && key == LogicalKeyboardKey.arrowDown) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.pageUp) {
          _scrollByPage(true);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.pageDown) {
          _scrollByPage(false);
          return KeyEventResult.handled;
        }
        if (isCtrl && key == LogicalKeyboardKey.keyA) {
          ref.read(selectionProvider.notifier).selectAll(allIds);
          return KeyEventResult.handled;
        }
        if (!isCtrl && key == LogicalKeyboardKey.arrowDown) {
          _moveHighlight(allIds.length, _columns);
          return KeyEventResult.handled;
        }
        if (!isCtrl && key == LogicalKeyboardKey.arrowUp) {
          _moveHighlight(allIds.length, -_columns);
          return KeyEventResult.handled;
        }
        if (!isCtrl && key == LogicalKeyboardKey.arrowRight) {
          _moveHighlight(allIds.length, 1);
          return KeyEventResult.handled;
        }
        if (!isCtrl && key == LogicalKeyboardKey.arrowLeft) {
          _moveHighlight(allIds.length, -1);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            key == LogicalKeyboardKey.space) {
          activateHighlighted();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: (_) => _focusNode.requestFocus(),
        child: Scaffold(
          body: LayoutBuilder(builder: (context, constraints) {
            final cols = ((constraints.maxWidth - 48) / 240).ceil();
            _columns = cols < 1 ? 1 : cols;
            // 同期中で表示する項目がまだ無い間は、カードの形のスケルトンを出す
            if (state.isSyncing && displayReal.isEmpty) {
              return const SkeletonGrid();
            }
            final keyToDisplayIndex = <Key, int>{
              for (var i = 0; i < displayReal.length; i++)
                if (displayReal[i] case final r?)
                  if (_itemKeys[allIds[r]] case final k?) k: i
            };
            return SkeletonScope(
                child: GridView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.all(24),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 220,
                  childAspectRatio: 0.7,
                  crossAxisSpacing: 20,
                  mainAxisSpacing: 20),
              itemCount: displayReal.length,
              // 項目が消えて並びが詰まる時、各項目をキーで追跡して状態を保つ
              findChildIndexCallback: (key) {
                final i = keyToDisplayIndex[key];
                return i;
              },
              itemBuilder: (context, displayIndex) {
                final real = displayReal[displayIndex];
                if (real == null) return const SkeletonCard();
                final index = real;
                final id = allIds[index];
                final itemKey = _itemKeys.putIfAbsent(id, () => GlobalKey());
                if (index < subFolders.length) {
                  return _ReflowItem(
                      key: itemKey,
                      id: id,
                      appear: newIds.contains(id),
                      child: _FolderItem(
                          path: subFolders[index],
                          shelfId: widget.shelfId,
                          index: index,
                          allIds: allIds,
                          highlighted: index == _highlightIndex));
                }
                return _ReflowItem(
                    key: itemKey,
                    id: id,
                    appear: newIds.contains(id),
                    child: _BookItem(
                        book: currentBooks[index - subFolders.length],
                        index: index,
                        allIds: allIds,
                        highlighted: index == _highlightIndex));
              },
            ));
          }),
        ),
      ),
    );
  }
}

// 複数選択中に、選択済みの項目を右クリック（長押し）した場合はこちらを優先する。
// お気に入り切替/削除を選択中の全項目（本・ディレクトリ混在）にまとめて適用する。
Future<bool> _showBatchMenuIfApplicable({
  required BuildContext context,
  required WidgetRef ref,
  required Offset globalPosition,
  required String shelfId,
  required String itemId,
}) async {
  final selection = ref.read(selectionProvider);
  if (selection.selectedIds.length <= 1 ||
      !selection.selectedIds.contains(itemId)) {
    return false;
  }
  final libState = ref.read(libraryProvider);
  final ids = selection.selectedIds;
  final selectedBooks =
      libState.books.where((b) => ids.contains(b.id)).toList();
  final selectedFolderPaths =
      ids.where((id) => !selectedBooks.any((b) => b.id == id)).toList();
  final shelf = libState.shelves
      .firstWhere((s) => s.id == shelfId, orElse: () => libState.shelves.first);
  final allFav = selectedBooks.every((b) => b.isFavorite) &&
      selectedFolderPaths.every((path) => shelf.favoriteFolders.contains(path));

  final loc = AppLocalizations.of(context)!;
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final selected = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
        globalPosition & const Size(1, 1), Offset.zero & overlay.size),
    items: [
      PopupMenuItem(
          value: 'favorite',
          child: Text(allFav ? loc.removeFromFavorites : loc.addToFavorites)),
      PopupMenuItem(value: 'delete', child: Text(loc.delete)),
    ],
  );
  final notifier = ref.read(libraryProvider.notifier);
  switch (selected) {
    case 'favorite':
      for (final b in selectedBooks) {
        if (b.isFavorite != !allFav) await notifier.toggleBookFavorite(b);
      }
      for (final path in selectedFolderPaths) {
        await notifier.toggleFolderFavorite(shelfId, path, !allFav);
      }
      break;
    case 'delete':
      final allSucceeded = await animatedRemove(
          ref, [...selectedBooks.map((b) => b.id), ...selectedFolderPaths],
          () async {
        var ok = true;
        for (final b in selectedBooks) {
          if (!await notifier.removeBook(b.id)) ok = false;
        }
        for (final path in selectedFolderPaths) {
          if (!await notifier.removeFolder(shelfId, path)) ok = false;
        }
        return ok;
      });
      ref.read(selectionProvider.notifier).clear();
      if (!allSucceeded && context.mounted) {
        showAppBanner(context, AppLocalizations.of(context)!.deleteFailed);
      }
      break;
  }
  return true;
}

class _FolderItem extends ConsumerStatefulWidget {
  final String path, shelfId;
  final int index;
  final List<String> allIds;
  final bool highlighted;
  const _FolderItem(
      {
      required this.path,
      required this.shelfId,
      required this.index,
      required this.allIds,
      this.highlighted = false});
  @override
  ConsumerState<_FolderItem> createState() => _FolderItemState();
}

class _FolderItemState extends ConsumerState<_FolderItem> {
  bool _hover = false;

  // 表紙スタックのサムネイルが1枚ずつ非同期にデコードされて次々と
  // ポップインして見える(ちらつき)のを防ぐため、全サムネイルの
  // precacheが完了するまでスタック表示自体を保留する
  List<String> _precachingPaths = const [];
  bool _thumbsReady = false;

  void _ensureThumbsPrecached(List<String> paths) {
    if (listEquals(_precachingPaths, paths)) return;
    _precachingPaths = paths;
    _thumbsReady = paths.isEmpty;
    if (paths.isEmpty) return;
    Future.wait(paths.map((path) =>
            precacheImage(thumbProvider(path), context).catchError((_) {})))
        .then((_) {
      if (mounted && listEquals(_precachingPaths, paths)) {
        setState(() => _thumbsReady = true);
      }
    });
  }

  Future<void> _removeFolder() async {
    final loc = AppLocalizations.of(context)!;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(loc.deleteFolderTitle),
        content: Text(loc.deleteFolderConfirm),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(loc.cancel)),
          TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(loc.delete)),
        ],
      ),
    );
    if (confirm == true) {
      final success = await animatedRemove(
          ref,
          [widget.path],
          () => ref
              .read(libraryProvider.notifier)
              .removeFolder(widget.shelfId, widget.path));
      if (!success && mounted) {
        showAppBanner(context, loc.deleteFailed);
      }
    }
  }

  Future<void> _showFolderMenu(Offset globalPosition, String fName,
      List<String> segments, bool isAnyFavorite) async {
    if (await _showBatchMenuIfApplicable(
        context: context,
        ref: ref,
        globalPosition: globalPosition,
        shelfId: widget.shelfId,
        itemId: widget.path)) {
      return;
    }
    if (!mounted) return;
    final loc = AppLocalizations.of(context)!;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
          globalPosition & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
            value: 'favorite',
            child: Text(
                isAnyFavorite ? loc.removeFromFavorites : loc.addToFavorites)),
        PopupMenuItem(value: 'newtab', child: Text(loc.openInNewTab)),
        PopupMenuItem(value: 'delete', child: Text(loc.delete)),
      ],
    );
    if (!mounted) return;
    switch (selected) {
      case 'favorite':
        ref
            .read(libraryProvider.notifier)
            .toggleFolderFavorite(widget.shelfId, widget.path, !isAnyFavorite);
        break;
      case 'delete':
        _removeFolder();
        break;
      case 'newtab':
        ref.read(tabProvider.notifier).navigateTo(widget.shelfId,
            path: widget.path,
            title: fName,
            segments: segments,
            openInNewTab: true);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final state = ref.watch(libraryProvider);
    final tab =
        ref.watch(tabProvider).tabs[ref.watch(tabProvider).currentIndex];
    final isChecked =
        ref.watch(selectionProvider).selectedIds.contains(widget.path);
    final fName = p.basename(widget.path);

    final booksInFolder = state.books.where((b) =>
        b.shelfId == widget.shelfId && bookIsWithinFolder(b, widget.path));
    final currentShelf = state.shelves.firstWhere((s) => s.id == widget.shelfId,
        orElse: () => state.shelves.first);
    final isAnyFavorite = currentShelf.favoriteFolders.contains(widget.path);

    final sortedBooks =
        booksInDisplayOrder(booksInFolder.toList(), widget.path);

    final thumbBooks = sortedBooks.take(5).toList().reversed.toList();
    _ensureThumbsPrecached(thumbBooks
        .map((b) => b.thumbnailPath)
        .whereType<String>()
        .toList());

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Column(children: [
        Expanded(
            child: Container(
          // Card自体の枠線はサムネイル画像がカードいっぱいに描かれて隠れて
          // しまうため、Cardの外側(デフォルトmarginの隙間)に枠を描く
          margin: kBlockThumbMargin,
          decoration: blockThumbDecoration(context,
              highlighted: widget.highlighted),
          child: Card(
          margin: EdgeInsets.zero,
          shape: blockThumbInnerShape,
          clipBehavior: Clip.antiAlias,
          color: colorScheme.surfaceContainerHighest,
          elevation: 0,
          child: Listener(
            onPointerDown: (e) {
              if (e.buttons == 4) {
                ref.read(tabProvider.notifier).navigateTo(widget.shelfId,
                    path: widget.path,
                    title: fName,
                    segments: [...tab.segments, fName],
                    openInNewTab: true);
              }
            },
            child: GestureDetector(
              onSecondaryTapDown: (details) => _showFolderMenu(
                  details.globalPosition,
                  fName,
                  [...tab.segments, fName],
                  isAnyFavorite),
              onLongPressStart: (details) => _showFolderMenu(
                  details.globalPosition,
                  fName,
                  [...tab.segments, fName],
                  isAnyFavorite),
              child: InkWell(
                onTap: () {
                  if (HardwareKeyboard.instance.isControlPressed) {
                    ref
                        .read(selectionProvider.notifier)
                        .toggle(widget.path, widget.index);
                  } else if (HardwareKeyboard.instance.isShiftPressed) {
                    ref
                        .read(selectionProvider.notifier)
                        .selectRange(widget.index, widget.allIds);
                  } else {
                    ref.read(tabProvider.notifier).navigateTo(widget.shelfId,
                        path: widget.path,
                        title: fName,
                        segments: [...tab.segments, fName]);
                  }
                },
                child: Stack(children: [
                  if (thumbBooks.isEmpty)
                    Center(
                        child: Icon(Icons.folder,
                            size: 64, color: colorScheme.onSurfaceVariant))
                  else if (!_thumbsReady)
                    // 表紙の画像をデコードしている間はスケルトンを出す
                    const Positioned.fill(child: SkeletonBox())
                  else
                    ...thumbBooks.asMap().entries.map((entry) {
                      final i = entry.key;
                      final b = entry.value;
                      return Positioned(
                        top: 0,
                        bottom: 0,
                        left: i * 8.0,
                        right: (thumbBooks.length - 1 - i) * 8.0,
                        child: b.thumbnailPath != null
                            ? Image(image: thumbProvider(b.thumbnailPath!), frameBuilder: thumbFrameBuilder(),
                                fit: BoxFit.cover,
                                gaplessPlayback: true,
                                color: i < thumbBooks.length - 1
                                    ? Colors.black.withOpacity(0.3)
                                    : null,
                                colorBlendMode: i < thumbBooks.length - 1
                                    ? BlendMode.darken
                                    : null)
                            : Container(
                                color: colorScheme.surfaceContainerHigh),
                      );
                    }),
                  if (booksInFolder.isNotEmpty)
                    Positioned(
                      bottom: 8,
                      left: (thumbBooks.length - 1) * 8.0 + 8.0,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacity(0.8),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          AppLocalizations.of(context)!
                              .fileCount(booksInFolder.length),
                          style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.bold),
                        ),
                      ),
                    ),
                  if (_hover || isChecked)
                    Positioned(
                        top: 4,
                        left: 4,
                        child: Checkbox(
                            value: isChecked,
                            onChanged: (_) => ref
                                .read(selectionProvider.notifier)
                                .toggle(widget.path, widget.index))),
                  if (isAnyFavorite)
                    const Positioned(
                        top: 4,
                        right: 4,
                        child: Icon(Icons.star, color: Colors.amber, size: 18)),
                ]),
              ),
            ),
          ),
        ),
        )),
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 4.0),
            child: Tooltip(
              message: fName,
              child: SizedBox(
                height: 48,
                child: Text(fName,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 13, fontWeight: FontWeight.w500, height: 1.1),
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis),
              ),
            )),
      ]),
    );
  }
}

class _BookItem extends ConsumerStatefulWidget {
  final Book book;
  final int index;
  final List<String> allIds;
  final bool highlighted;
  const _BookItem(
      {
      required this.book,
      required this.index,
      required this.allIds,
      this.highlighted = false});
  @override
  ConsumerState<_BookItem> createState() => _BookItemState();
}

class _BookItemState extends ConsumerState<_BookItem> {
  bool _hover = false;

  Future<void> _showBookMenu(
      Offset globalPosition, List<String> segments) async {
    if (await _showBatchMenuIfApplicable(
        context: context,
        ref: ref,
        globalPosition: globalPosition,
        shelfId: widget.book.shelfId,
        itemId: widget.book.id)) {
      return;
    }
    if (!mounted) return;
    final loc = AppLocalizations.of(context)!;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
          globalPosition & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        PopupMenuItem(
            value: 'favorite',
            child: Text(widget.book.isFavorite
                ? loc.removeFromFavorites
                : loc.addToFavorites)),
        PopupMenuItem(value: 'newtab', child: Text(loc.openInNewTab)),
        PopupMenuItem(value: 'delete', child: Text(loc.delete)),
      ],
    );
    if (!mounted) return;
    switch (selected) {
      case 'favorite':
        ref.read(libraryProvider.notifier).toggleBookFavorite(widget.book);
        break;
      case 'delete':
        final success = await animatedRemove(ref, [widget.book.id],
            () => ref.read(libraryProvider.notifier).removeBook(widget.book.id));
        if (!success && mounted) {
          showAppBanner(context, loc.deleteFailed);
        }
        break;
      case 'newtab':
        ref.read(tabProvider.notifier).openBook(
            widget.book.id, widget.book.title, true,
            segments: segments);
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final tab =
        ref.watch(tabProvider).tabs[ref.watch(tabProvider).currentIndex];
    final isChecked =
        ref.watch(selectionProvider).selectedIds.contains(widget.book.id);
    final segments = [...tab.segments, widget.book.title];
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: Column(children: [
        Expanded(
            child: Container(
          margin: kBlockThumbMargin,
          decoration: blockThumbDecoration(context,
              highlighted: widget.highlighted),
          child: Card(
          margin: EdgeInsets.zero,
          shape: blockThumbInnerShape,
          clipBehavior: Clip.antiAlias,
          elevation: 0,
          child: Stack(children: [
            Listener(
              onPointerDown: (e) {
                if (e.buttons == 4) {
                  ref.read(tabProvider.notifier).openBook(
                      widget.book.id, widget.book.title, true,
                      segments: segments);
                }
              },
              child: GestureDetector(
                onSecondaryTapDown: (details) =>
                    _showBookMenu(details.globalPosition, segments),
                onLongPressStart: (details) =>
                    _showBookMenu(details.globalPosition, segments),
                child: InkWell(
                  onTap: () {
                    if (HardwareKeyboard.instance.isControlPressed) {
                      ref
                          .read(selectionProvider.notifier)
                          .toggle(widget.book.id, widget.index);
                    } else if (HardwareKeyboard.instance.isShiftPressed) {
                      ref
                          .read(selectionProvider.notifier)
                          .selectRange(widget.index, widget.allIds);
                    } else {
                      ref.read(tabProvider.notifier).openBook(
                          widget.book.id, widget.book.title, false,
                          segments: segments);
                    }
                  },
                  child: widget.book.thumbnailPath != null
                      ? Image(image: thumbProvider(widget.book.thumbnailPath!), frameBuilder: thumbFrameBuilder(),
                          fit: BoxFit.contain,
                          width: double.infinity,
                          height: double.infinity,
                          gaplessPlayback: true)
                      : const Center(child: Icon(Icons.book, size: 64)),
                ),
              ),
            ),
            Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                child: ReadProgressBar(book: widget.book)),
            if (_hover || isChecked)
              Positioned(
                  top: 4,
                  left: 4,
                  child: Checkbox(
                      value: isChecked,
                      onChanged: (v) => ref
                          .read(selectionProvider.notifier)
                          .toggle(widget.book.id, widget.index))),
            if (widget.book.isFavorite)
              const Positioned(
                  top: 4,
                  right: 4,
                  child: Icon(Icons.star, color: Colors.amber, size: 18)),
          ]),
        ),
        )),
        Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4.0, vertical: 4.0),
            child: SizedBox(
              height: 48,
              child: Text(widget.book.title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w500, height: 1.1),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis),
            )),
      ]),
    );
  }
}

/// 削除の確定前に、消える項目をフェードアウトさせるための、項目IDの集合
final removingIdsProvider = StateProvider<Set<String>>((ref) => const {});

const _kReflowDuration = Duration(milliseconds: 260);
// 追加・削除の項目が滑る距離
const double _kSlideDistance = 40;

/// [ids]の項目を縮小しながら消すアニメーションを見せてから[action]を実行する。
/// 項目が実際に消えた後は、残りの項目が[_ReflowItem]で滑らかに詰まる
Future<bool> animatedRemove(
    WidgetRef ref, Iterable<String> ids, Future<bool> Function() action) async {
  final notifier = ref.read(removingIdsProvider.notifier);
  notifier.state = {...notifier.state, ...ids};
  await Future<void>.delayed(const Duration(milliseconds: 200));
  try {
    return await action();
  } finally {
    notifier.state = notifier.state.difference(ids.toSet());
  }
}

/// グリッドの1項目を包む。①削除予定ならフェードアウト、②並び位置が変わったら
/// 元の位置から新しい位置へ滑らせる（スクロールによる見た目の移動は含めない）
class _ReflowItem extends ConsumerStatefulWidget {
  final String id;
  final bool appear; // 今回新しく現れた項目か（最初の1回だけ出現アニメーションを付ける）
  final Widget child;
  const _ReflowItem(
      {super.key,
      required this.id,
      required this.child,
      this.appear = false});
  @override
  ConsumerState<_ReflowItem> createState() => _ReflowItemState();
}

class _ReflowItemState extends ConsumerState<_ReflowItem>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: _kReflowDuration);
  Offset? _lastPos; // スクロール量を足した、中身の座標系での位置
  Offset _from = Offset.zero; // 新しい位置から見た、アニメーション開始時のずれ

  Offset get _offset =>
      _from * (1 - Curves.easeOutCubic.transform(_c.value));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  void _trackPosition() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final scroll = Scrollable.maybeOf(context)?.position.pixels ?? 0;
    final pos = box.localToGlobal(Offset.zero) + Offset(0, scroll);
    final last = _lastPos;
    _lastPos = pos;
    if (last == null || (last - pos).distance < 1) return;
    // 途中で再度動く時は、今見えている位置から続ける
    _from = last + _offset - pos;
    _c.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) {
    final removing = ref.watch(removingIdsProvider).contains(widget.id);
    WidgetsBinding.instance.addPostFrameCallback((_) => _trackPosition());
    return AnimatedBuilder(
      animation: _c,
      builder: (_, child) => Transform.translate(offset: _offset, child: child),
      // 削除予定の項目は、下へ滑りながら消える。追加された項目は、下から滑って現れる
      child: TweenAnimationBuilder<double>(
        tween: Tween(end: removing ? 1 : 0),
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeIn,
        builder: (_, out, child) => Transform.translate(
            offset: Offset(0, _kSlideDistance * out),
            child: Opacity(opacity: 1 - out, child: child)),
        child: TweenAnimationBuilder<double>(
          // beginは最初のbuildでしか使われないので、後から再buildされても再生されない
          tween: Tween(begin: widget.appear ? 0 : 1, end: 1),
          duration: _kReflowDuration,
          curve: Curves.easeOutCubic,
          builder: (_, t, child) => Transform.translate(
              offset: Offset(0, _kSlideDistance * (1 - t)),
              child: Opacity(opacity: t, child: child)),
          child: IgnorePointer(ignoring: removing, child: widget.child),
        ),
      ),
    );
  }
}
