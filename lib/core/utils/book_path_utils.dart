import 'dart:io';
import 'package:path/path.dart' as p;
import '../../features/library/models/book.dart';
import '../../features/library/models/shelf.dart';
import '../services/file_service.dart';
import 'sort_utils.dart';

// ディレクトリ単位のグルーピング（きょうだい本探索・お気に入りディレクトリ・検索・
// ディレクトリ削除）に使う値を、プラットフォームに応じて統一的に取り出す。
// デスクトップではBook.filePathが実パスなのでそのままdirname等が使えるが、
// AndroidではfilePathがSAFのcontent:// URIになり意味を持たないため、
// シェルフルートからの相対パス(Book.relPath)を使う。
//
// TabItem.pathやShelf.favoriteFoldersに保存される「ディレクトリを指す文字列」は、
// デスクトップでは実パス、Androidではrelet相当の相対パスであり、
// どちらもプラットフォーム内で一貫して使われる前提

/// 本が属するディレクトリを示すキー（同じディレクトリの本同士は同じ値になる。
/// switchBook()のきょうだい本探索に使う）
String bookFolderKey(Book book) {
  if (Platform.isAndroid && book.relPath != null) {
    final dir = p.dirname(book.relPath!);
    // シェルフルート直下の本はp.dirnameが"."を返すが、他の関数群と合わせて
    // ルートは空文字列で表す
    return dir == '.' ? '' : dir;
  }
  return p.dirname(book.filePath);
}

/// 本がcurrentPath直下（ディレクトリを介さず）にあるかどうかを判定する
/// （ShelfScreenでの本一覧絞り込みに使う）
bool bookIsAtFolder(Book book, String currentPath) =>
    bookFolderKey(book) == currentPath;

/// currentPath直下に見えるべきサブディレクトリのパスを返す（bookがcurrentPath
/// 自身にある場合はnull）。ShelfScreenのディレクトリ一覧生成に使う
String? immediateChildFolder(Book book, String currentPath) {
  final dir = bookFolderKey(book);
  if (dir == currentPath) return null;
  if (Platform.isAndroid && book.relPath != null) {
    final isDescendant =
        currentPath.isEmpty ? dir.isNotEmpty : dir.startsWith('$currentPath/');
    if (!isDescendant) return null;
    final remainder =
        currentPath.isEmpty ? dir : dir.substring(currentPath.length + 1);
    final firstSegment = remainder.split('/').first;
    return currentPath.isEmpty ? firstSegment : '$currentPath/$firstSegment';
  }
  if (!dir.startsWith(currentPath + p.separator)) return null;
  final rel = p.relative(dir, from: currentPath).split(p.separator).first;
  return p.join(currentPath, rel);
}

/// 指定したディレクトリ（またはその配下）に属する本かどうかを判定する
/// （removeFolder()のディレクトリ配下一括削除に使う）
bool bookIsWithinFolder(Book book, String folderPath) {
  if (Platform.isAndroid && book.relPath != null) {
    return book.relPath == folderPath ||
        book.relPath!.startsWith('$folderPath/');
  }
  return book.filePath == folderPath ||
      book.filePath.startsWith(folderPath + p.separator);
}

/// 本からシェルフルートまでの、全ての祖先ディレクトリのパスを列挙する
/// （ディレクトリ名の部分一致検索に使う。bookshelf_sidebar/library_searchで使用）
List<String> ancestorFolders(Book book, String shelfRootPath) {
  final result = <String>[];
  if (Platform.isAndroid && book.relPath != null) {
    var dir = p.dirname(book.relPath!);
    while (dir != '.' && dir.isNotEmpty) {
      result.add(dir);
      dir = p.dirname(dir);
    }
    return result;
  }
  var dir = p.dirname(book.filePath);
  while (dir != shelfRootPath && p.isWithin(shelfRootPath, dir)) {
    result.add(dir);
    dir = p.dirname(dir);
  }
  return result;
}

/// ディレクトリパスを、シェルフルートからの相対セグメント（パンくず用）に分解する
List<String> relativeFolderSegments(String folderPath, String shelfRootPath) {
  if (Platform.isAndroid) {
    // Android上ではfolderPath自体が既にシェルフルートからの相対パス
    if (folderPath.isEmpty || folderPath == '.') return [];
    return folderPath.split('/');
  }
  final rel = p.relative(folderPath, from: shelfRootPath);
  return rel == '.' ? [] : rel.split(p.separator);
}

/// ディレクトリの表示名（パンくずのラベル）を取り出す
String folderDisplayName(String folderPath) {
  if (Platform.isAndroid) {
    return folderPath.split('/').last;
  }
  return p.basename(folderPath);
}

/// シェルフ自体（ルート）を指す「パス文字列」。ShelfScreenのcurrentPath初期値や、
/// 本棚を(サブディレクトリではなく)ルートから開く際のnavigateTo(path: ...)に使う。
/// デスクトップではshelf.folderPath自身がそのままルートを表すが、Androidでは
/// folderPathがSAFのcontent:// URIになり、relPathベースの相対パス体系
/// （ルート = 空文字列）とは別物のため、Android専用に空文字列を返す
String shelfRootPath(Shelf shelf) {
  if (Platform.isAndroid) return '';
  return shelf.folderPath;
}

/// [books]（[folderPath]配下の本）を、そのディレクトリを開いた時の表示順に並べて
/// 先頭から[limit]冊返す。サブディレクトリ（ディレクトリ名の自然順、中身も同じ規則で
/// 再帰）を先に、その後にディレクトリ直下の本を並べる。ディレクトリの表紙は
/// この先頭の本を使う（全階層をフラットにタイトル順で並べると、画面に見える
/// 先頭と食い違う）
List<Book> booksInDisplayOrder(List<Book> books, String folderPath,
    {int limit = 5}) {
  final result = <Book>[];
  final direct = <Book>[];
  final groups = <String, List<Book>>{};
  for (final b in books) {
    final child = immediateChildFolder(b, folderPath);
    if (child == null) {
      direct.add(b);
    } else {
      (groups[child] ??= []).add(b);
    }
  }
  final folders = groups.keys.toList()
    ..sort((a, b) =>
        SortUtils.compareNatural(folderDisplayName(a), folderDisplayName(b)));
  for (final f in folders) {
    if (result.length >= limit) return result;
    result.addAll(booksInDisplayOrder(groups[f]!, f,
        limit: limit - result.length));
  }
  if (result.length < limit) {
    result.addAll(SortUtils.sortBooks(direct).take(limit - result.length));
  }
  return result;
}

/// 走査で見つけたファイルが、currentPath直下にあるかどうかを判定する
/// （同期中の登録待ちをスケルトンで見せる際に、bookIsAtFolderと同じ規則で使う）
bool scannedFileIsAtFolder(ScannedFile file, String currentPath) {
  if (Platform.isAndroid && file.relPath != null) {
    final dir = p.dirname(file.relPath!);
    return (dir == '.' ? '' : dir) == currentPath;
  }
  return p.dirname(file.path) == currentPath;
}

/// 走査で見つけたファイルについて、currentPath直下に見えるべきサブディレクトリを返す
/// （[immediateChildFolder]の[ScannedFile]版。currentPath自身にある場合はnull）
String? pendingChildFolder(ScannedFile file, String currentPath) {
  final String dir;
  if (Platform.isAndroid && file.relPath != null) {
    final d = p.dirname(file.relPath!);
    dir = d == '.' ? '' : d;
    if (dir == currentPath) return null;
    final isDescendant =
        currentPath.isEmpty ? dir.isNotEmpty : dir.startsWith('$currentPath/');
    if (!isDescendant) return null;
    final remainder =
        currentPath.isEmpty ? dir : dir.substring(currentPath.length + 1);
    final first = remainder.split('/').first;
    return currentPath.isEmpty ? first : '$currentPath/$first';
  }
  dir = p.dirname(file.path);
  if (dir == currentPath || !dir.startsWith(currentPath + p.separator)) {
    return null;
  }
  final rel = p.relative(dir, from: currentPath).split(p.separator).first;
  return p.join(currentPath, rel);
}
