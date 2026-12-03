import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:file_picker/file_picker.dart';
import 'package:docman/docman.dart';
import 'package:path/path.dart' as p;

// スキャンで見つかった1件分の情報。デスクトップでは実パスをそのまま扱うが、
// AndroidはSAF(content://)のため、ディレクトリ単位のグルーピング（きょうだい本
// 探索・お気に入りディレクトリ・検索）に使う相対パスを別途持たせる
class ScannedFile {
  final String path; // 実パス(desktop) or content:// URI(Android)。Book.filePathに保存する
  final String name; // 拡張子を除いた表示名。Book.titleに使う
  final String ext; // 拡張子（ドット無し・小文字。例: "pdf"）。AndroidではURI文字列の
  // 末尾一致に頼らず、実際のファイル名から判定するためscan時に保持しておく
  final String? relPath; // Android専用：シェルフルートからの相対パス（例: "Sub/name.cbz"）
  final int? size; // ファイルサイズ(バイト)。中身の変化検知に使う
  final DateTime? modified; // 最終更新日時。取得不能な場合はnull（中身の変化検知に使う）
  const ScannedFile(
      {required this.path,
      required this.name,
      required this.ext,
      this.relPath,
      this.size,
      this.modified});
}

class FileService {
  /// Flatpak 内かどうかを確認する
  bool get _isRunningInFlatpak =>
      Platform.environment.containsKey('FLATPAK_ID');

  // Androidではpathがcontent:// URIになり、その末尾(basename)は本来の
  // ディレクトリ名と一致しないため、選択したディレクトリの表示名を別途返す
  Future<({String path, String name})?> pickFolder() async {
    if (Platform.isAndroid) {
      // SAFの文書ピッカー。ディレクトリ選択と同時に永続的なアクセス権限が付与される
      final dir = await DocMan.pick.directory();
      if (dir == null) return null;
      return (path: dir.uri, name: dir.name);
    }
    String? path;
    // Flatpak 環境では、サンドボックス外の zenity を呼び出す
    if (_isRunningInFlatpak) {
      path = await _pickFolderViaFlatpakSpawn();
    } else {
      // 通常環境では file_picker を使用
      try {
        path = await FilePicker.platform.getDirectoryPath(dialogTitle: 'ディレクトリを選択');
      } catch (e) {
        path = null;
      }
    }
    if (path == null) return null;
    return (path: path, name: p.basename(path));
  }

  /// flatpak-spawn --host を使って、ホストOS上の zenity を直接呼び出す
  Future<String?> _pickFolderViaFlatpakSpawn() async {
    try {
      final result = await Process.run(
        'flatpak-spawn',
        [
          '--host',
          'zenity',
          '--file-selection',
          '--directory',
          '--title=ディレクトリを選択',
        ],
      );
      if (result.exitCode == 0) {
        final path = (result.stdout as String).trim();
        return path.isEmpty ? null : path;
      }
      return null;
    } catch (e) {
      // flatpak-spawn が失敗した場合は file_picker にフォールバック
      try {
        return await FilePicker.platform.getDirectoryPath(dialogTitle: 'ディレクトリを選択');
      } catch (_) {
        return null;
      }
    }
  }

  // statを同時に発行する数。1件ずつ待つと、ファイル数に比例して遅くなる
  static const _kStatConcurrency = 32;

  static bool _isBookExt(String ext) =>
      ext == '.pdf' || ext == '.cbz' || ext == '.zip' || ext == '.epub';

  /// [folderPath]以下の本を全て列挙する。[recursive]がfalseなら直下だけ
  Future<List<ScannedFile>> scanFolder(String folderPath,
      {bool recursive = true}) async {
    if (Platform.isAndroid) {
      return _scanFolderAndroid(folderPath, '', recursive: recursive);
    }
    return _scanLocal(folderPath, recursive: recursive);
  }

  /// 本棚[folderPath]の中の、[dirPath]直下の本だけを列挙する。
  /// デスクトップの[dirPath]は実パス、Androidでは本棚ルートからの相対パス
  Future<List<ScannedFile>> scanDirectory(
      String folderPath, String dirPath) async {
    if (Platform.isAndroid) {
      return _scanFolderAndroid(folderPath, dirPath, recursive: false);
    }
    return _scanLocal(dirPath, recursive: false);
  }

  Future<List<ScannedFile>> _scanLocal(String path,
      {required bool recursive}) async {
    final dir = Directory(path);
    if (!await dir.exists()) return [];
    final found = <File>[];
    try {
      await for (final entity
          in dir.list(recursive: recursive, followLinks: false)) {
        if (entity is File &&
            _isBookExt(p.extension(entity.path).toLowerCase())) {
          found.add(entity);
        }
      }
    } catch (_) {
      // 権限エラーなどでスキャンが途中中断しても、それまでに集めたファイルは返す
    }
    final files = <ScannedFile>[];
    for (var i = 0; i < found.length; i += _kStatConcurrency) {
      final chunk = found.skip(i).take(_kStatConcurrency).toList();
      final stats = await Future.wait(chunk.map((f) async {
        try {
          return await f.stat();
        } catch (_) {
          return null;
        }
      }));
      for (var j = 0; j < chunk.length; j++) {
        final stat = stats[j];
        if (stat == null) continue;
        final path = chunk[j].path;
        files.add(ScannedFile(
            path: path,
            name: p.basenameWithoutExtension(path),
            ext: p.extension(path).toLowerCase().substring(1),
            size: stat.size,
            modified: stat.modified));
      }
    }
    return files;
  }

  // SAFのlistDocuments()は直下の子のみを返すため、サブディレクトリは自前で再帰する
  Future<List<ScannedFile>> _scanFolderAndroid(String folderUri, String subPath,
      {required bool recursive}) async {
    final files = <ScannedFile>[];
    try {
      var dir = await DocumentFile.fromUri(folderUri);
      if (dir == null || !dir.isDirectory) return [];
      // サブディレクトリは、ルートから1階層ずつたどって探す
      for (final seg in subPath.split('/').where((s) => s.isNotEmpty)) {
        final next = (await dir!.listDocuments())
            .where((c) => c.isDirectory && c.name == seg)
            .firstOrNull;
        if (next == null) return [];
        dir = next;
      }
      await _walkAndroidDir(dir!, subPath, files, recursive: recursive);
    } catch (_) {
      // 権限エラーなどでスキャンが途中中断しても、それまでに集めたファイルは返す
    }
    return files;
  }

  Future<void> _walkAndroidDir(
      DocumentFile dir, String relPrefix, List<ScannedFile> out,
      {bool recursive = true}) async {
    final children = await dir.listDocuments();
    for (final child in children) {
      final rel = relPrefix.isEmpty ? child.name : '$relPrefix/${child.name}';
      if (child.isDirectory) {
        if (recursive) await _walkAndroidDir(child, rel, out);
      } else {
        final ext = p.extension(child.name).toLowerCase();
        if (ext == '.pdf' ||
              ext == '.cbz' ||
              ext == '.zip' ||
              ext == '.epub') {
          out.add(ScannedFile(
              path: child.uri,
              name: p.basenameWithoutExtension(child.name),
              ext: ext.substring(1),
              relPath: rel,
              size: child.size,
              modified: child.lastModifiedDate));
        }
      }
    }
  }

  /// 実パス(desktop)またはcontent:// URI(Android)からバイト列を読み込む
  ///
  /// 注意: Androidでdoc.read()はファイル全体をプラットフォームチャンネル経由で
  /// Uint8Listとして転送するため、大きなPDF/CBZ（数十MB）ではエンコード用の
  /// 直接バイトバッファ確保だけで実質2倍のメモリを要求しOutOfMemoryErrorで
  /// アプリごと落ちる（実機で62冊のPDF小説ディレクトリを同期中に確認済み）。
  /// ページ描画やZIP展開のように大きい可能性があるファイルには使わず、
  /// 必ずmaterializeLocalFile()経由でローカルFile化してから扱うこと
  static Future<Uint8List> readBytes(String pathOrUri) async {
    if (Platform.isAndroid && pathOrUri.startsWith('content://')) {
      final doc = await DocumentFile.fromUri(pathOrUri);
      final bytes = await doc?.read();
      if (bytes == null) {
        throw FileSystemException('SAF経由でのファイル読み込みに失敗しました', pathOrUri);
      }
      return bytes;
    }
    return File(pathOrUri).readAsBytes();
  }

  /// 実パス(desktop)またはcontent:// URI(Android)を指すローカルの実File化する。
  /// Androidではdocmanのcache()でネイティブ側のストリームコピー（アプリの
  /// キャッシュ領域へディスク間コピー）を行うため、readBytes()と違い
  /// ファイルサイズに関わらずプラットフォームチャンネル越しに巨大なバイト列を
  /// 転送することがなく安全。PDF(pdfx.openFile)やCBZ(archive.InputFileStream)の
  /// ように、ファイルパスから直接ストリーミング処理できる場面で使う
  static Future<File> materializeLocalFile(String pathOrUri) async {
    if (Platform.isAndroid && pathOrUri.startsWith('content://')) {
      final doc = await DocumentFile.fromUri(pathOrUri);
      final cached = await doc?.cache();
      if (cached == null) {
        throw FileSystemException('SAF経由でのファイルキャッシュに失敗しました', pathOrUri);
      }
      return cached;
    }
    return File(pathOrUri);
  }

  Future<bool> moveToTrash(String filePath) async {
    if (Platform.isAndroid) {
      // Androidにはゴミ箱の概念が無いため、SAF経由で直接削除する
      try {
        final doc = await DocumentFile.fromUri(filePath);
        return await doc?.delete() ?? false;
      } catch (_) {
        return false;
      }
    }
    try {
      final result = await Process.run('gio', ['trash', filePath]);
      if (result.exitCode == 0) return true;
    } catch (_) {
      // gioコマンド自体が無い環境ではここに来る。下のFile.delete()へフォールバック
    }
    try {
      final file = File(filePath);
      if (await file.exists()) await file.delete();
      return true;
    } catch (_) {
      return false;
    }
  }

  String generateShelfId(String folderPath) {
    return md5.convert(utf8.encode(folderPath)).toString();
  }

  String extractBookTitle(String filePath) {
    return p.basenameWithoutExtension(filePath);
  }
}
