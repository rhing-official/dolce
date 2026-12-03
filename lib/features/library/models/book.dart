import 'package:hive/hive.dart';

part 'book.g.dart';

@HiveType(typeId: 2)
enum BookFormat {
  @HiveField(0)
  pdf,
  @HiveField(1)
  cbz,
  @HiveField(2)
  epub,
}

@HiveType(typeId: 0)
class Book extends HiveObject {
  @HiveField(0)
  late String id;

  @HiveField(1)
  late String title;

  @HiveField(2)
  late String filePath;

  @HiveField(3)
  late String shelfId;

  @HiveField(4)
  late BookFormat format;

  @HiveField(5)
  late int totalPages;

  @HiveField(6)
  late int lastPage;

  @HiveField(7)
  late bool isFinished;

  @HiveField(8)
  late DateTime addedAt;

  @HiveField(9)
  String? thumbnailPath;

  @HiveField(10, defaultValue: false)
  bool isFavorite = false; // ★お気に入り追加

  @HiveField(11)
  double? number; // ComicInfo.xml の <Number>（巻数順ソート用）

  // ★Android専用：SAF(content://)ではfilePathが実パスではなくなるため、
  // シェルフルートからの相対パス（例: "SubDir/name.cbz"）をディレクトリ単位の
  // グルーピング（きょうだい本探索・お気に入りディレクトリ・検索等）に使う。
  // デスクトップでは常にnullのままで、既存通りfilePathのdirnameを使う
  @HiveField(12)
  String? relPath;

  // ★中身の変化検知用：同じfilePathのままファイルの中身だけ差し替えられた
  // ケース（ComicInfo.xmlの追加・更新等）をsyncAllで検知するための基準値。
  // 旧バージョンのデータには存在しないため、どちらもnullな間は「まだ基準値を
  // 記録していない」ことを意味し、初回同期時に値の比較をせず黙って記録するだけにする
  @HiveField(13)
  int? fileSize;

  @HiveField(14)
  DateTime? fileModifiedAt;
}
