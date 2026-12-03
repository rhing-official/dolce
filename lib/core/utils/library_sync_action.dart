import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/library/providers/library_provider.dart';
import '../../l10n/app_localizations.dart';
import '../widgets/app_banner.dart';

/// 全本棚を再スキャンして一覧を更新し、結果をバナーで知らせる。
/// F5・パスバーの更新ボタン・モバイルのナビから共通で使う。
/// 同期中に再度呼ばれた場合は、新たに走らせず、実行中の同期を中止する
Future<void> refreshLibrary(BuildContext context, WidgetRef ref) async {
  final notifier = ref.read(libraryProvider.notifier);
  if (ref.read(libraryProvider).isSyncing) {
    debugPrint('[Sync] 同期中のため中止します');
    notifier.cancelSync();
    return;
  }
  debugPrint('[Sync] 更新が要求されました');
  final result = await notifier.syncAll();
  if (!context.mounted) return;
  final loc = AppLocalizations.of(context)!;
  showAppBanner(
      context,
      result.cancelled
          ? loc.syncCancelledBanner
          : result.added == 0 && result.updated == 0 && result.removed == 0
              ? loc.syncNoChangesBanner
              : loc.syncUpdatedBanner(
                  result.added, result.updated, result.removed),
      duration: const Duration(seconds: 3));
}
