import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../core/theme/block_theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../providers/settings_provider.dart';
import '../models/app_settings.dart';
import '../../../core/utils/color_hex.dart';
import '../../../core/utils/platform_utils.dart';
import '../../../core/widgets/app_banner.dart';
import '../../../core/widgets/mobile_nav_popup.dart';
import '../../../l10n/app_localizations.dart';

class SettingsScreen extends ConsumerStatefulWidget {
  final bool isActive;
  const SettingsScreen({super.key, this.isActive = true});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  final FocusNode _focusNode = FocusNode();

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
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final loc = AppLocalizations.of(context)!;

    return Focus(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: (node, event) => KeyEventResult.ignored,
        child: Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _focusNode.requestFocus(),
            child: Scaffold(
              appBar: AppBar(title: Text(loc.settings)),
              body: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Text(loc.languageSection,
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  RadioListTile<AppLanguage>(
                    title: Text(loc.languageJapanese),
                    value: AppLanguage.ja,
                    groupValue: settings.language,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state = settings.copyWith(language: val);
                    },
                  ),
                  RadioListTile<AppLanguage>(
                    title: Text(loc.languageEnglish),
                    value: AppLanguage.en,
                    groupValue: settings.language,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state = settings.copyWith(language: val);
                    },
                  ),
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Text(loc.themeSection,
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  RadioListTile<AppTheme>(
                    title: Text(loc.themeSystem),
                    value: AppTheme.system,
                    groupValue: settings.theme,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state = settings.copyWith(theme: val);
                    },
                  ),
                  RadioListTile<AppTheme>(
                    title: Text(loc.themeLight),
                    value: AppTheme.light,
                    groupValue: settings.theme,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state = settings.copyWith(theme: val);
                    },
                  ),
                  RadioListTile<AppTheme>(
                    title: Text(loc.themeDark),
                    value: AppTheme.dark,
                    groupValue: settings.theme,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state = settings.copyWith(theme: val);
                    },
                  ),
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Text(loc.accentColorSection,
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: Wrap(spacing: 14, runSpacing: 14, children: [
                      for (final value in settings.accentPalette)
                        _AccentSwatch(
                          color: Color(value),
                          selected: settings.accentColor == value,
                          onTap: () => notifier.state =
                              settings.copyWith(accentColor: value),
                          // 長押し/右クリックで削除できる
                          onDelete: () =>
                              _confirmDeletePreset(context, ref, value),
                        ),
                    ]),
                  ),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 16),
                    child: _AccentHexField(),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Text(loc.accentTextColorSection,
                        style: Theme.of(context).textTheme.titleSmall),
                  ),
                  for (final (value, label) in [
                    (AccentTextColor.auto, loc.accentTextAuto),
                    (AccentTextColor.black, loc.accentTextBlack),
                    (AccentTextColor.white, loc.accentTextWhite),
                  ])
                    RadioListTile<AccentTextColor>(
                      title: Text(label),
                      value: value,
                      groupValue: settings.accentTextColor,
                      onChanged: (val) {
                        if (val != null) {
                          notifier.state =
                              settings.copyWith(accentTextColor: val);
                        }
                      },
                    ),
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Text(loc.pageDirectionSection,
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  RadioListTile<PageDirection>(
                    title: Text(loc.pageDirectionLeftTitle),
                    subtitle: Text(loc.pageDirectionLeftSubtitle),
                    value: PageDirection.leftToNext,
                    groupValue: settings.pageDirection,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state = settings.copyWith(pageDirection: val);
                    },
                  ),
                  RadioListTile<PageDirection>(
                    title: Text(loc.pageDirectionRightTitle),
                    subtitle: Text(loc.pageDirectionRightSubtitle),
                    value: PageDirection.rightToNext,
                    groupValue: settings.pageDirection,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state = settings.copyWith(pageDirection: val);
                    },
                  ),
                  if (!isMobilePlatform) ...[
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Text(loc.sidebarPositionSection,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    RadioListTile<SidebarPosition>(
                      title: Text(loc.sidebarPositionLeft),
                      value: SidebarPosition.left,
                      groupValue: settings.sidebarPosition,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(sidebarPosition: val);
                      },
                    ),
                    RadioListTile<SidebarPosition>(
                      title: Text(loc.sidebarPositionRight),
                      value: SidebarPosition.right,
                      groupValue: settings.sidebarPosition,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(sidebarPosition: val);
                      },
                    ),
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Text(loc.tabBarPositionSection,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    RadioListTile<TabBarPosition>(
                      title: Text(loc.tabBarPositionTop),
                      value: TabBarPosition.top,
                      groupValue: settings.tabBarPosition,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state = settings.copyWith(tabBarPosition: val);
                      },
                    ),
                    RadioListTile<TabBarPosition>(
                      title: Text(loc.tabBarPositionLeft),
                      value: TabBarPosition.left,
                      groupValue: settings.tabBarPosition,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state = settings.copyWith(tabBarPosition: val);
                      },
                    ),
                    RadioListTile<TabBarPosition>(
                      title: Text(loc.tabBarPositionRight),
                      value: TabBarPosition.right,
                      groupValue: settings.tabBarPosition,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state = settings.copyWith(tabBarPosition: val);
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                      child: Text(loc.tabBarPositionOuterEdgeHint,
                          style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    ),
                    RadioListTile<OuterEdgeElement>(
                      title: Text(loc.outerEdgeVerticalTabs),
                      value: OuterEdgeElement.verticalTabs,
                      groupValue: settings.outerEdgeElement,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(outerEdgeElement: val);
                      },
                    ),
                    RadioListTile<OuterEdgeElement>(
                      title: Text(loc.outerEdgeSidebar),
                      subtitle: Text(loc.outerEdgeSidebarSubtitle),
                      value: OuterEdgeElement.sidebar,
                      groupValue: settings.outerEdgeElement,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(outerEdgeElement: val);
                      },
                    ),
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Text(loc.fullscreenBehaviorSection,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    RadioListTile<FullscreenBehavior>(
                      title: Text(loc.fullscreenOnViewerOnly),
                      subtitle: Text(loc.fullscreenOnViewerOnlySubtitle),
                      value: FullscreenBehavior.onViewerOnly,
                      groupValue: settings.fullscreenBehavior,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(fullscreenBehavior: val);
                      },
                    ),
                    RadioListTile<FullscreenBehavior>(
                      title: Text(loc.fullscreenAlwaysOnLaunch),
                      value: FullscreenBehavior.alwaysOnLaunch,
                      groupValue: settings.fullscreenBehavior,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(fullscreenBehavior: val);
                      },
                    ),
                  ],
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Text(loc.launchTabSection,
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  RadioListTile<LaunchTabBehavior>(
                    title: Text(loc.launchTabResumeLastBook),
                    value: LaunchTabBehavior.resumeLastBook,
                    groupValue: settings.launchTabBehavior,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state =
                            settings.copyWith(launchTabBehavior: val);
                    },
                  ),
                  RadioListTile<LaunchTabBehavior>(
                    title: Text(loc.launchTabAlwaysLibrary),
                    subtitle: Text(loc.launchTabAlwaysLibrarySubtitle),
                    value: LaunchTabBehavior.alwaysLibrary,
                    groupValue: settings.launchTabBehavior,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state =
                            settings.copyWith(launchTabBehavior: val);
                    },
                  ),
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.all(16.0),
                    child: Text(loc.settingsFavoritesOpenModeSection,
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  RadioListTile<SettingsFavoritesOpenMode>(
                    title: Text(loc.openInNewTab),
                    subtitle: Text(loc.openModeNewTabSubtitle),
                    value: SettingsFavoritesOpenMode.newTab,
                    groupValue: settings.settingsFavoritesOpenMode,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state =
                            settings.copyWith(settingsFavoritesOpenMode: val);
                    },
                  ),
                  RadioListTile<SettingsFavoritesOpenMode>(
                    title: Text(loc.openModeToggleInPlace),
                    subtitle: Text(loc.openModeToggleInPlaceSubtitle),
                    value: SettingsFavoritesOpenMode.toggleInPlace,
                    groupValue: settings.settingsFavoritesOpenMode,
                    onChanged: (val) {
                      if (val != null)
                        notifier.state =
                            settings.copyWith(settingsFavoritesOpenMode: val);
                    },
                  ),
                  if (!isMobilePlatform) ...[
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Text(loc.middleClickSection,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    RadioListTile<MiddleClickTabBehavior>(
                      title: Text(loc.middleClickSwitchToNewTab),
                      value: MiddleClickTabBehavior.switchToNewTab,
                      groupValue: settings.middleClickTabBehavior,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(middleClickTabBehavior: val);
                      },
                    ),
                    RadioListTile<MiddleClickTabBehavior>(
                      title: Text(loc.middleClickStayOnCurrentTab),
                      subtitle: Text(loc.middleClickStayOnCurrentTabSubtitle),
                      value: MiddleClickTabBehavior.stayOnCurrentTab,
                      groupValue: settings.middleClickTabBehavior,
                      onChanged: (val) {
                        if (val != null)
                          notifier.state =
                              settings.copyWith(middleClickTabBehavior: val);
                      },
                    ),
                  ],
                  if (isMobilePlatform) ...[
                    const Divider(),
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: Text(loc.mobileNavIconsSection,
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(loc.mobileNavIconsHint,
                          style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Text(
                          loc.mobileNavIconsLimit(mobileNavVisibleLimit(
                              MediaQuery.sizeOf(context).shortestSide -
                                  kMobileNavPillInset,
                              settings.effectiveMobileNavIconOrder.length)),
                          style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant)),
                    ),
                    _MobileNavIconSettingsList(
                        settings: settings, notifier: notifier),
                  ],
                ],
              ),
            )));
  }
}

// モバイルのナビゲーションポップアップに並べるアイコンの表示/非表示・並び順を
// 設定するリスト。チェックを外すとpopup右端のハンバーガーメニューへ収納され、
// ドラッグで並び順を変更できる
class _MobileNavIconSettingsList extends StatelessWidget {
  final AppSettings settings;
  final SettingsNotifier notifier;
  const _MobileNavIconSettingsList(
      {required this.settings, required this.notifier});

  @override
  Widget build(BuildContext context) {
    final order = settings.effectiveMobileNavIconOrder;
    final hidden = settings.effectiveMobileNavHiddenIcons.toSet();
    // 端末の幅で決まる上限。縦向きでも収まるよう、短辺で計算する
    final limit = mobileNavVisibleLimit(
        MediaQuery.sizeOf(context).shortestSide - kMobileNavPillInset,
        order.length);
    final shownCount = order.where((id) => !hidden.contains(id)).length;
    return ReorderableListView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      onReorder: (oldIndex, newIndex) {
        final newOrder = List<String>.from(order);
        if (newIndex > oldIndex) newIndex -= 1;
        final id = newOrder.removeAt(oldIndex);
        newOrder.insert(newIndex, id);
        notifier.state = settings.copyWith(mobileNavIconOrder: newOrder);
      },
      children: [
        for (final id in order)
          CheckboxListTile(
            key: ValueKey(id),
            secondary: Icon(mobileNavIconMeta(context, id).$1),
            title: Text(mobileNavIconMeta(context, id).$2),
            value: !hidden.contains(id),
            // 上限までチェックされていたら、未チェックのものは選べない
            onChanged: hidden.contains(id) && shownCount >= limit
                ? null
                : (checked) {
              final newHidden = Set<String>.from(hidden);
              checked == true ? newHidden.remove(id) : newHidden.add(id);
              notifier.state =
                  settings.copyWith(mobileNavHiddenIcons: newHidden.toList());
            },
          ),
      ],
    );
  }
}

/// 登録したプリセット色の削除確認。OKで一覧から外す（現在のアクセントは変えない）
Future<void> _confirmDeletePreset(
    BuildContext context, WidgetRef ref, int value) async {
  final loc = AppLocalizations.of(context)!;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(loc.accentPresetDeleteMessage),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(loc.cancel)),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(loc.accentPresetDeleteConfirm)),
      ],
    ),
  );
  if (ok != true) return;
  final settings = ref.read(settingsProvider);
  ref.read(settingsProvider.notifier).state = settings.copyWith(
      customAccentColors:
          settings.customAccentColors.where((c) => c != value).toList(),
      hiddenAccentPresets: kAccentPresets.contains(value)
          ? [...settings.hiddenAccentPresets, value]
          : null);
}

/// アクセントカラーの選択用スウォッチ（版画の角丸の箱。選択中はチェック付き）
class _AccentSwatch extends StatelessWidget {
  final Color color;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback? onDelete;
  const _AccentSwatch(
      {required this.color,
      required this.selected,
      required this.onTap,
      this.onDelete});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 3, bottom: 3),
      child: blockMaterialBox(
        context,
        color: color,
        child: InkWell(
          onTap: onTap,
          onLongPress: onDelete,
          onSecondaryTap: onDelete,
          child: SizedBox(
            width: 44,
            height: 44,
            child: selected
                ? Icon(Icons.check,
                    color: ThemeData.estimateBrightnessForColor(color) ==
                            Brightness.dark
                        ? Colors.white
                        : Colors.black)
                : null,
          ),
        ),
      ),
    );
  }
}

/// アクセントカラーのカラーコード（#RRGGBB）入力欄。6桁そろった時点で即時に
/// 反映し、Enterで確定する（形式が違う時はエラーを出す）。入力途中ではエラーを
/// 出さない。透明度は扱わない（版画UIのアクセントは常に不透明）
class _AccentHexField extends ConsumerStatefulWidget {
  const _AccentHexField();

  @override
  ConsumerState<_AccentHexField> createState() => _AccentHexFieldState();
}

class _AccentHexFieldState extends ConsumerState<_AccentHexField> {
  late final TextEditingController _controller = TextEditingController(
      text: _hexOf(ref.read(settingsProvider).accentColor));
  bool _showError = false;

  static String _hexOf(int argb) =>
      Color(argb).toHexString().replaceFirst('#', '');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _apply() {
    final color = tryParseHexColor(_controller.text);
    if (color == null) return;
    final settings = ref.read(settingsProvider);
    if (settings.accentColor == color.toARGB32()) return;
    ref.read(settingsProvider.notifier).state =
        settings.copyWith(accentColor: color.toARGB32());
  }

  void _register() {
    final loc = AppLocalizations.of(context)!;
    final settings = ref.read(settingsProvider);
    ref.read(settingsProvider.notifier).state = settings.copyWith(
        customAccentColors: [
          ...settings.customAccentColors,
          settings.accentColor
        ]);
    showAppBanner(context, loc.accentColorAddedBanner);
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final current = ref.watch(settingsProvider);
    final accent = Color(current.accentColor);
    final registered = current.accentPalette.contains(current.accentColor);
    // プリセットのタップなど、入力以外で色が変わった時は入力欄の文字も追従する
    ref.listen<int>(settingsProvider.select((s) => s.accentColor),
        (previous, next) {
      if (tryParseHexColor(_controller.text)?.toARGB32() == next) return;
      _controller.text = _hexOf(next);
      setState(() => _showError = false);
    });
    return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
      // 現在のアクセントのプレビュー
      Padding(
        padding: const EdgeInsets.only(right: 3, bottom: 7),
        child: blockMaterialBox(context,
            color: accent, child: const SizedBox(width: 44, height: 44)),
      ),
      const SizedBox(width: 16),
      SizedBox(
        width: 260,
        child: BlockFieldFrame(
          label: loc.accentColorCode,
          child: TextField(
            controller: _controller,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]')),
              LengthLimitingTextInputFormatter(6),
            ],
            style: TextStyle(color: scheme.onSurface),
            decoration: InputDecoration(
              prefixText: '#',
              hintText: 'F08300',
              counterText: '',
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              errorText: _showError ? loc.accentColorFormatError : null,
              // ボックスの中にコピーと「プリセットに登録」を並べる
              suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  icon: const Icon(Icons.copy_outlined, size: 20),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: accent.toHexString()));
                    showAppBanner(context, loc.accentColorCopiedBanner);
                  },
                ),
                IconButton(
                  icon: const Icon(Icons.add, size: 22),
                  onPressed: registered ? null : _register,
                ),
              ]),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
            onChanged: (text) {
              if (_showError) setState(() => _showError = false);
              if (text.length == 6) _apply();
            },
            onSubmitted: (text) {
              if (tryParseHexColor(text) == null) {
                setState(() => _showError = true);
              } else {
                _apply();
              }
            },
          ),
        ),
      ),
    ]);
  }
}
