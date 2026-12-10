import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../../core/theme/block_theme.dart';
import '../../../core/theme/chrome_motion.dart';
import '../../../core/widgets/skeleton.dart';
import '../../../core/widgets/glass_panel.dart';
import '../models/toc_entry.dart';
import '../models/read_state.dart';
import '../providers/viewer_provider.dart';
import '../widgets/epub_reader.dart';
import '../../../core/providers/tab_provider.dart';
import '../../../core/utils/platform_utils.dart';
import '../../../core/widgets/interactive_swipe_back.dart'
    show kSwipeGestureVelocityThreshold, popSlideDuration, popSlideCurve;
import '../../../core/widgets/mobile_nav_popup.dart';
import '../../../core/utils/system_nav_bar_inset.dart';
import '../../settings/providers/settings_provider.dart';
import '../../settings/models/app_settings.dart';
import '../../../l10n/app_localizations.dart';

// app.dart側でサイドバーがこのメニューと重ならないよう高さを共有する。
// 120だとページ数表示行+Slider+ページ送りボタン行の実際の高さに対して
// 6px足りず、デスクトップ・モバイル両方の下部パネルで
// 「BOTTOM OVERFLOWED BY 6.0 PIXELS」が発生していたため126に修正
// （以前はモバイル側だけ_kMobileNavRowExtraHeightで個別に帳尻を
// 合わせていたが、根本原因はプラットフォーム共通のこちら側だった）
const double kViewerBottomMenuHeight = 126;

// モバイルでは、この下にナビゲーションポップアップの行を同じパネル内に
// 追加で積む分の高さ（区切り線とその余白込み）
const double _kMobileNavRowExtraHeight = kMobileNavPopupHeight + 8;

// 下メニューを指で引いて離した時に、出すか隠すかを決める。[value]は0（隠れる）〜
// 1（出る）の現在位置、[velocityY]は縦方向の速さ（px/s、上向きが負）。
// 弾く速さが閾値以上ならその向きを優先し、遅ければ位置が半分を超えているかで決める
bool resolveMenuSettle(double value, double velocityY) {
  if (velocityY <= -kSwipeGestureVelocityThreshold) return true;
  if (velocityY >= kSwipeGestureVelocityThreshold) return false;
  return value > 0.5;
}

// 画面の下端で、メニューを引き出すために縦ドラッグを受ける領域の高さ
const double _kMenuPullEdgeHeight = 28;

class ViewerScreen extends ConsumerStatefulWidget {
  final String bookId;
  final bool isActive;
  const ViewerScreen({super.key, required this.bookId, this.isActive = true});
  @override
  ConsumerState<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends ConsumerState<ViewerScreen>
    with SingleTickerProviderStateMixin {
  final TransformationController _transformationController =
      TransformationController();
  final FocusNode _focusNode = FocusNode();

  // InteractiveViewer自身のonInteractionStart/Update/Endで1本指スワイプを
  // 検知するための状態。ジェスチャーアリーナで内側のScaleGestureRecognizerが
  // 勝った場合のみ発火するため、外側GestureDetector.onVerticalDragEndの
  // フォールバックとして並行して持つ（どちらが勝っても本の切替が機能する）
  int _ivStartPointerCount = 0;
  bool _ivSwipeCancelled = false;
  bool _switchBookHandledForThisGesture = false;

  // 下部メニューバーのスライド(showUI)をAnimationControllerで駆動する。
  // ガラス効果(BackdropFilter)はスライド中の毎フレーム再計算が非常に重いため、
  // スライド中はブラー無しの不透明背景に切り替え、静止した時だけガラスにする
  // （サイドバーで実際に発生したジャンクと同じ原因を先回りして回避する）。
  // 速さ・イージングは他のクローム（サイドバー・パスバー）と共通の
  // [kChromeSlideDuration]等に揃える
  late final AnimationController _menuAnim = AnimationController(
      vsync: this, duration: kChromeSlideDuration);
  late final Animation<double> _menuCurve = CurvedAnimation(
      parent: _menuAnim,
      curve: kChromeSlideCurve,
      reverseCurve: kChromeSlideReverseCurve);
  bool? _wasShowUI;
  // 指でメニューを引いている間と、離した後に位置が確定するまでの間はtrue。
  // この間は曲線を通さず、_menuAnimの値をそのままメニューの位置にして指に追従させる
  bool _menuFollowing = false;

  double get _menuSlideDistance =>
      kViewerBottomMenuHeight +
      (isMobilePlatform ? _kMobileNavRowExtraHeight : 0.0) +
      10;

  void _menuDragStart() {
    _menuAnim.stop();
    setState(() => _menuFollowing = true);
  }

  void _menuDragUpdate(DragUpdateDetails d) {
    _menuAnim.value =
        (_menuAnim.value - d.delta.dy / _menuSlideDistance).clamp(0.0, 1.0);
  }

  void _menuDragEnd(double velocityY, ViewerNotifier notifier) {
    final target = resolveMenuSettle(_menuAnim.value, velocityY);
    // build()のshowUI変化の検知が、遅いforward()/reverse()で確定の動きを
    // 上書きしないよう、先に覚えさせてから状態を更新する
    _wasShowUI = target;
    notifier.setUI(target);
    _menuAnim
        .animateTo(target ? 1.0 : 0.0,
            duration: popSlideDuration, curve: popSlideCurve)
        .whenCompleteOrCancel(() {
      if (mounted) setState(() => _menuFollowing = false);
    });
  }

  // 自動めくり秒数の選択パネル（長押しのままドラッグして選択 + 自由入力）
  static const List<int> _autoPagePresets = [3, 5, 10, 15, 30];
  OverlayEntry? _autoMenuEntry;
  final List<GlobalKey> _autoItemKeys =
      List.generate(_autoPagePresets.length, (_) => GlobalKey());
  final ValueNotifier<int?> _autoHover = ValueNotifier(null);
  // テキストボックスの内容は、プリセット選択や再オープンで上書きしない
  // （一度入力/表示した内容を次回もそのまま保持する）
  late final TextEditingController _autoText = TextEditingController();
  bool _autoTextInitialized = false;

  // フォーカスはタブがアクティブになった時と画面タップ時(onTapUp)のみ取得する。
  // buildのたびにrequestFocusすると、サイドバーの検索欄など他所にフォーカスが
  // ある状態でも、無関係な再ビルドのたびにフォーカスを奪ってしまう
  @override
  void initState() {
    super.initState();
    if (widget.isActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNode.requestFocus();
      });
      _applyImmersiveModeIfAndroid();
    }
  }

  @override
  void didUpdateWidget(covariant ViewerScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.isActive && widget.isActive) {
      _focusNode.requestFocus();
      _applyImmersiveModeIfAndroid();
      if (ref.read(autoPlayPrefProvider)) {
        ref.read(viewerProvider(widget.bookId).notifier).startAutoPlay();
      }
    } else if (oldWidget.isActive && !widget.isActive) {
      _restoreSystemUiIfAndroid();
      ref
          .read(viewerProvider(widget.bookId).notifier)
          .stopAutoPlay(keepPref: true);
    }
    if (oldWidget.bookId != widget.bookId) {
      ref
          .read(viewerProvider(oldWidget.bookId).notifier)
          .stopAutoPlay(keepPref: true);
    }
  }

  // Androidの3ボタン/ジェスチャーナビゲーションバーは、下部メニューの
  // アイコン行と重なり誤タップの原因になる（実機検証で確認済み）ため、
  // ビューア表示中はイマーシブモードで隠す。上端から下スワイプすれば
  // 一時的に再表示できる(immersiveSticky)。デスクトップには存在しない
  // 概念なのでAndroidのみで行う
  void _applyImmersiveModeIfAndroid() {
    if (!Platform.isAndroid) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  void _restoreSystemUiIfAndroid() {
    if (!Platform.isAndroid) return;
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  // _transformationControllerの最新スケールを都度評価する。build()内の
  // ローカル変数isZoomedは、そのビルド時点のスナップショットでしかなく、
  // ジェスチャーのコールバックはビルドの外側で非同期に呼ばれるため、
  // こちらを使わないと古い値を掴んだまま判定してしまう
  bool isZoomedNow() =>
      _transformationController.value.getMaxScaleOnAxis() > 1.01;

  // モバイルのみ：InteractiveViewer自身のonInteractionStart/Update/Endで
  // 1本指の縦スワイプを検知し、外側GestureDetector.onVerticalDragEndが
  // ジェスチャーアリーナで負けて発火しなかった場合のフォールバックとして
  // 同じswitchBookを呼ぶ（詳細はフィールド定義のコメント参照）
  void _onViewerInteractionStart(ScaleStartDetails details) {
    _ivStartPointerCount = details.pointerCount;
    _ivSwipeCancelled = isZoomedNow() || details.pointerCount != 1;
    _switchBookHandledForThisGesture = false;
  }

  void _onViewerInteractionUpdate(ScaleUpdateDetails details) {
    // 途中で2本目の指が触れてピンチに変わったら、スワイプ候補から外す
    if (details.pointerCount != 1) _ivSwipeCancelled = true;
  }

  void _onViewerInteractionEnd(
      ScaleEndDetails details, ViewerNotifier notifier) {
    final candidate = !_ivSwipeCancelled &&
        _ivStartPointerCount == 1 &&
        !isZoomedNow() &&
        notifier.epub == null &&
        !_switchBookHandledForThisGesture;
    if (candidate) {
      final velocityY = details.velocity.pixelsPerSecond.dy;
      if (velocityY <= -kSwipeGestureVelocityThreshold) {
        _switchBookHandledForThisGesture = true;
        notifier.switchBook(true);
      } else if (velocityY >= kSwipeGestureVelocityThreshold) {
        _switchBookHandledForThisGesture = true;
        notifier.switchBook(false);
      }
    }
    // 未ズームなら、パン判定の間に紛れ込んだわずかな変換を単位行列へ戻す
    if (!isZoomedNow()) {
      _transformationController.value = Matrix4.identity();
    }
  }

  // モバイルのみ：外側GestureDetector.onVerticalDragEndから呼ぶ。
  // _onViewerInteractionEndと同じ判定・同じ共有フラグを使い、
  // どちらが先に発火しても二重に本が切り替わらないようにする
  void _handleVerticalSwipeFromOuter(
      DragEndDetails details, ViewerNotifier notifier) {
    if (isZoomedNow() || _switchBookHandledForThisGesture) return;
    final velocity = details.primaryVelocity ?? 0;
    if (velocity <= -kSwipeGestureVelocityThreshold) {
      _switchBookHandledForThisGesture = true;
      notifier.switchBook(true);
    } else if (velocity >= kSwipeGestureVelocityThreshold) {
      _switchBookHandledForThisGesture = true;
      notifier.switchBook(false);
    }
  }

  void _handleZoom(PointerScrollEvent event) {
    final double zoomFactor = event.scrollDelta.dy > 0 ? 0.9 : 1.1;
    final double currentScale =
        _transformationController.value.getMaxScaleOnAxis();
    final double newScale = (currentScale * zoomFactor).clamp(1.0, 10.0);
    if (newScale == 1.0 && currentScale == 1.0) {
      _transformationController.value = Matrix4.identity();
      return;
    }
    final Offset localCursor = event.localPosition;
    final Matrix4 matrix = _transformationController.value;
    final double dx =
        (localCursor.dx - matrix.getTranslation().x) / currentScale;
    final double dy =
        (localCursor.dy - matrix.getTranslation().y) / currentScale;
    setState(() {
      _transformationController.value = Matrix4.identity()
        ..translate(
            localCursor.dx - dx * newScale, localCursor.dy - dy * newScale)
        ..scale(newScale);
    });
  }

  @override
  void dispose() {
    if (widget.isActive) _restoreSystemUiIfAndroid();
    _closeAutoPageMenu();
    _autoHover.dispose();
    _autoText.dispose();
    _transformationController.dispose();
    _focusNode.dispose();
    _menuAnim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(viewerProvider(widget.bookId));
    final notifier = ref.read(viewerProvider(widget.bookId).notifier);
    notifier.autoPageBlocked =
        () => _transformationController.value.getMaxScaleOnAxis() > 1.01;
    final settings = ref.watch(settingsProvider);
    final tabNotifier = ref.read(tabProvider.notifier);
    final bool isLeftToNext =
        settings.pageDirection == PageDirection.leftToNext;

    // このタブが実際に表示されている時だけファイルを開いてページ画像を読み込む
    // （IndexedStackは全タブを同時にbuildするため、isActiveで絞らないと
    // 非表示の背景タブも一斉にファイルを開いてしまう）。
    // ロード中(isLoading)でもFocus等のウィジェットツリーは常に維持し、
    // 下のGestureDetector/Image部分だけをスピナー表示に切り替える
    // （以前はここで早期returnしてFocusごと取り除いていたため、ロード完了
    // までの間に押した↑/↓等のキー操作が拾われず消える不具合があった）
    if (widget.isActive) notifier.ensureActive();

    if (_wasShowUI != state.showUI) {
      _wasShowUI = state.showUI;
      _menuFollowing = false;
      state.showUI ? _menuAnim.forward() : _menuAnim.reverse();
    }

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      descendantsAreFocusable: false,
      onKeyEvent: (node, event) {
        final isDown = event is KeyDownEvent;
        final isRepeat = event is KeyRepeatEvent;
        if (!isDown && !isRepeat) return KeyEventResult.ignored;
        final key = event.logicalKey;
        final isCtrl = HardwareKeyboard.instance.isControlPressed;
        final isAlt = HardwareKeyboard.instance.isAltPressed;

        // ★ Ctrl+Tab などのブラウザ制御系は無視（親ウィジェットにスルーさせる）
        if (isCtrl && key == LogicalKeyboardKey.tab)
          return KeyEventResult.ignored;

        if (isDown) {
          if (key == LogicalKeyboardKey.escape) {
            final tabState = ref.read(tabProvider);
            tabNotifier.closeBook(tabState.tabs[tabState.currentIndex]);
            return KeyEventResult.handled;
          }

          if (isCtrl) {
            if (key == LogicalKeyboardKey.arrowLeft ||
                key == LogicalKeyboardKey.numpad4) {
              isLeftToNext
                  ? notifier.jumpToPage(state.totalPages - 1)
                  : notifier.jumpToPage(0);
              return KeyEventResult.handled;
            }
            if (key == LogicalKeyboardKey.arrowRight ||
                key == LogicalKeyboardKey.numpad6) {
              isLeftToNext
                  ? notifier.jumpToPage(0)
                  : notifier.jumpToPage(state.totalPages - 1);
              return KeyEventResult.handled;
            }
          }
          if (!isCtrl && !isAlt && key == LogicalKeyboardKey.keyT) {
            if (state.toc.isNotEmpty) _showToc(state, notifier);
            return KeyEventResult.handled;
          }
          if (!isCtrl && !isAlt && key == LogicalKeyboardKey.keyP) {
            notifier.toggleAutoPlay();
            return KeyEventResult.handled;
          }
          if (key == LogicalKeyboardKey.space ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter) {
            notifier.toggleUI();
            return KeyEventResult.handled;
          }
        }

        // ページめくり・本の切替は長押し中(KeyRepeatEvent)も連続して実行する
        // Alt+矢印はタブ履歴の戻る/進むショートカット(app.dartの
        // _onGlobalKey)と競合するため、ここでは処理しない
        if (!isCtrl && !isAlt) {
          if (key == LogicalKeyboardKey.arrowLeft ||
              key == LogicalKeyboardKey.numpad4) {
            notifier.nextPage();
            return KeyEventResult.handled;
          } else if (key == LogicalKeyboardKey.arrowRight ||
              key == LogicalKeyboardKey.numpad6) {
            notifier.previousPage();
            return KeyEventResult.handled;
          } else if (key == LogicalKeyboardKey.arrowDown) {
            notifier.switchBook(true);
            return KeyEventResult.handled;
          } else if (key == LogicalKeyboardKey.arrowUp) {
            notifier.switchBook(false);
            return KeyEventResult.handled;
          }
        }
        return KeyEventResult.ignored;
      },
      child: MouseRegion(
        cursor:
            state.showUI ? SystemMouseCursors.basic : SystemMouseCursors.none,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(children: [
            LayoutBuilder(builder: (context, constraints) {
              final width = constraints.maxWidth;
              final height = constraints.maxHeight;
              // ズーム未使用時（スケール1.0）はInteractiveViewer側に
              // パンできる余地が無く、パンを有効にしたままだと縦スワイプの
              // ジェスチャーアリーナを食い合ってしまう。ズーム中だけパンを
              // 有効にすることで、非ズーム時は下の縦スワイプ（本の切替）に
              // 確実にジェスチャーを渡す
              final isZoomed =
                  _transformationController.value.getMaxScaleOnAxis() > 1.01;
              return Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: (event) {
                  // EPUBはホイールで本文をスクロールするためズームしない
                  if (event is PointerScrollEvent && notifier.epub == null) {
                    _handleZoom(event);
                  }
                },
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  // 画面タップ3分割: 左1/3=前ページ・中央1/3=UI表示切替・
                  // 右1/3=次ページ（ページめくり方向はpageDirection設定で反転）
                  onTapUp: (details) {
                    _focusNode.requestFocus();
                    // ページ内リンク（目次・参照・URL）は3分割より優先する
                    final link =
                        _hitLink(details.localPosition, width, height, state);
                    if (link != null) {
                      _openLink(link, notifier);
                      return;
                    }
                    final dx = details.localPosition.dx;
                    if (dx < width / 3) {
                      isLeftToNext
                          ? notifier.nextPage()
                          : notifier.previousPage();
                    } else if (dx > width * 2 / 3) {
                      isLeftToNext
                          ? notifier.previousPage()
                          : notifier.nextPage();
                    } else {
                      notifier.toggleUI();
                    }
                  },
                  // モバイルのみ：縦スワイプで同ディレクトリ内の前/次の本へ遷移する
                  // （↑/↓キーのswitchBookとマッピングを揃える。上スワイプ＝
                  // 次の本＝↓キー、下スワイプ＝前の本＝↑キー）。ズーム中は
                  // パン操作を優先するためスキップする。この判定は、下の
                  // InteractiveViewer自身のonInteractionStart/Update/Endでも
                  // フォールバックとして並行して行っている（どちらがジェスチャー
                  // アリーナに勝っても本の切替が機能するようにするため）
                  onVerticalDragStart: isMobilePlatform && notifier.epub == null
                      ? (_) => _switchBookHandledForThisGesture = false
                      : null,
                  onVerticalDragEnd: isMobilePlatform && notifier.epub == null
                      ? (details) =>
                          _handleVerticalSwipeFromOuter(details, notifier)
                      : null,
                  child: SizedBox.expand(
                    child: notifier.epub != null
                        ? (notifier.chapterHtml == null
                            ? const TextSkeleton()
                            : EpubReader(
                                key: ValueKey(state.currentPage),
                                book: notifier.epub!,
                                chapterIndex: state.currentPage,
                                html: notifier.chapterHtml!,
                                takeAnchor: () {
                                  final a = notifier.pendingAnchor;
                                  notifier.pendingAnchor = null;
                                  return a;
                                },
                                onJump: (chapter, anchor) {
                                  notifier.pendingAnchor = anchor;
                                  notifier.jumpToPage(chapter);
                                },
                              ))
                        : InteractiveViewer(
                            transformationController: _transformationController,
                            minScale: 1.0,
                            maxScale: 10.0,
                            // デスクトップは従来どおりisZoomedのみでパンを許可する
                            // （ズーム操作自体はマウスホイールの_handleZoomで行う）。
                            // モバイルは、ズーム中に加えて、縦スワイプの候補を
                            // 追跡中（_ivSwipeCancelledがfalse）の間も許可するが、
                            // 未ズーム時はminScale:1.0でコンテンツがビューポートに
                            // ぴたり収まり、パンする余地が無いため見た目への
                            // 副作用は無い
                            panEnabled:
                                isZoomed || (isMobilePlatform && !_ivSwipeCancelled),
                            // ピンチズームはモバイルのみ有効化する。デスクトップは
                            // マウスホイールのみで操作する既存方針を変えない
                            scaleEnabled: isMobilePlatform,
                            onInteractionStart: isMobilePlatform
                                ? _onViewerInteractionStart
                                : null,
                            onInteractionUpdate: isMobilePlatform
                                ? _onViewerInteractionUpdate
                                : null,
                            onInteractionEnd: isMobilePlatform
                                ? (d) => _onViewerInteractionEnd(d, notifier)
                                : null,
                            child: Center(
                                child: notifier.currentPdfImage != null
                                    ? RawImage(
                                        image: notifier.currentPdfImage,
                                        fit: BoxFit.contain,
                                        width: double.infinity,
                                        height: double.infinity)
                                    : notifier.currentImageBytes != null
                                    ? Image.memory(notifier.currentImageBytes!,
                                        fit: BoxFit.contain,
                                        width: double.infinity,
                                        height: double.infinity,
                                        gaplessPlayback: true)
                                    : const PageSkeleton()),
                          ),
                  ),
                ),
              );
            }),
            AnimatedBuilder(
              animation: _menuCurve,
              builder: (context, _) {
                final t = _menuFollowing ? _menuAnim.value : _menuCurve.value;
                final slideDistance = _menuSlideDistance;
                // ビューアはシステムナビゲーションバーをイマーシブモードで
                // 隠しているため、ここでのMediaQuery.padding.bottomは常に0を
                // 返してしまう。バーがある他のページと下端の座標を揃えるため、
                // バーが表示されている時にキャッシュされた高さ分だけ持ち上げる
                final navBarLift =
                    Platform.isAndroid ? SystemNavBarInset.bottom : 0.0;
                return Positioned(
                  bottom: -slideDistance + slideDistance * t + navBarLift * t,
                  left: 0,
                  right: 0,
                  // 出ている間は、メニュー自体を下へ引いて隠せる
                  // （表示の切り替えで子の構成が変わらないよう、常に包み、隠れている間は
                  // ハンドラだけ外す）
                  child: !isMobilePlatform
                      ? _buildBottomMenu(settings, state, notifier)
                      : GestureDetector(
                          onVerticalDragStart:
                              state.showUI ? (_) => _menuDragStart() : null,
                          onVerticalDragUpdate:
                              state.showUI ? _menuDragUpdate : null,
                          onVerticalDragEnd: state.showUI
                              ? (d) => _menuDragEnd(
                                  d.primaryVelocity ?? 0, notifier)
                              : null,
                          onVerticalDragCancel: state.showUI
                              ? () => _menuDragEnd(0, notifier)
                              : null,
                          child: _buildBottomMenu(settings, state, notifier),
                        ),
                );
              },
            ),
            // 隠れている間は、画面の下端から上へ引いてメニューを出せる。
            // タップは下のページ送りへ通し、縦ドラッグだけを受ける
            if (isMobilePlatform && !state.showUI)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: _kMenuPullEdgeHeight +
                    (Platform.isAndroid ? SystemNavBarInset.bottom : 0.0),
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragStart: (_) => _menuDragStart(),
                  onVerticalDragUpdate: _menuDragUpdate,
                  onVerticalDragEnd: (d) =>
                      _menuDragEnd(d.primaryVelocity ?? 0, notifier),
                  onVerticalDragCancel: () => _menuDragEnd(0, notifier),
                ),
              ),
          ]),
        ),
      ),
    );
  }

  // ビューアは常に黒背景の読書画面なので、テーマ色ではなく黒基調のガラス
  // （半透明の黒＋ブラー）にする。開閉スライド中も含めて常時ガラス効果を
  // 適用する（以前はスライド中だけ不透明な黒にフォールバックしていたが、
  // このパネルはサイドバーよりずっと小さく、常時ガラスにしても体感できる
  // ジャンクは生じなかったため統一した）
  Widget _buildBottomMenu(AppSettings settings, state, notifier) {
    final bool isLeftToNext =
        settings.pageDirection == PageDirection.leftToNext;
    final loc = AppLocalizations.of(context)!;
    final fg = Theme.of(context).colorScheme.onSurface;
    final content = Column(children: [
      SizedBox(
        height: 30,
        child: Stack(children: [
          Positioned(
            left: 16,
            top: 0,
            bottom: 0,
            child: Center(
              child: Text('${state.totalPages}',
                  style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 18)),
            ),
          ),
          Positioned(
            right: 16,
            top: 0,
            bottom: 0,
            child: Center(
              child: Text('${state.currentPage + 1}',
                  style: TextStyle(color: fg.withValues(alpha: 0.7), fontSize: 18)),
            ),
          ),
        ]),
      ),
      Directionality(
          textDirection: isLeftToNext ? TextDirection.rtl : TextDirection.ltr,
          child: Slider(
              value: state.currentPage.toDouble(),
              max: (state.totalPages - 1).toDouble().clamp(0.0, double.infinity),
              onChanged: (v) => notifier.jumpToPage(v.toInt()))),
      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
        IconButton(
            tooltip: isLeftToNext ? loc.jumpToLastPage : loc.jumpToFirstPage,
            icon: Icon(Icons.skip_previous, color: fg),
            onPressed: () =>
                notifier.jumpToPage(isLeftToNext ? state.totalPages - 1 : 0)),
        IconButton(
            tooltip: isLeftToNext ? loc.jumpToFirstPage : loc.jumpToLastPage,
            icon: Icon(Icons.skip_next, color: fg),
            onPressed: () =>
                notifier.jumpToPage(isLeftToNext ? 0 : state.totalPages - 1)),
        if (state.toc.isNotEmpty)
          IconButton(
              tooltip: loc.tableOfContents,
              icon: Icon(Icons.list, color: fg),
              onPressed: () => _showToc(state, notifier)),
        // EPUBは章単位のため自動ページめくりは対象外
        if (notifier.epub == null) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onLongPressStart: (details) =>
                _showAutoPageMenu(details.globalPosition),
            onLongPressMoveUpdate: (details) =>
                _autoHover.value = _autoItemAt(details.globalPosition),
            onLongPressEnd: (details) {
              final index = _autoItemAt(details.globalPosition);
              if (index != null) _applyAutoPageSeconds(_autoPagePresets[index]);
            },
            // tooltip未指定の理由は向き固定ボタンと同じ（長押しが競合するため）
            // 長押しメニューと競合しないよう、ツールチップはホバー専用(manual)
            child: Tooltip(
              message: loc.autoPageTooltip,
              triggerMode: TooltipTriggerMode.manual,
              child: IconButton(
                  icon: Icon(state.autoPlay ? Icons.pause : Icons.play_arrow,
                      color: fg),
                  onPressed: notifier.toggleAutoPlay),
            ),
          ),
        ],
        const SizedBox(width: 8),
        IconButton(
            tooltip: isLeftToNext ? loc.nextBook : loc.previousBook,
            icon: _bookNavIcon(isNext: isLeftToNext),
            onPressed: () => notifier.switchBook(isLeftToNext)),
        IconButton(
            tooltip: isLeftToNext ? loc.previousBook : loc.nextBook,
            icon: _bookNavIcon(isNext: !isLeftToNext),
            onPressed: () => notifier.switchBook(!isLeftToNext)),
        // 画面の向き固定はAndroid専用（デスクトップはウィンドウが自由に
        // リサイズできるフローティングウィンドウで「向き」の概念が無い）。
        // タップで縦↔左90度をトグルし、長押しで右90度・180度も選べる
        // （タブレットではどちらの向きで持つか任意なため必須）
        if (Platform.isAndroid) ...[
          const SizedBox(width: 8),
          GestureDetector(
            onLongPressStart: (details) =>
                _showOrientationMenu(details.globalPosition),
            // tooltip未指定: IconButton標準のTooltipは長押しで自身を表示する
            // ため、指定するとこのGestureDetectorのonLongPressStartと
            // ジェスチャーが競合し、長押しメニューが開かなくなる
            child: IconButton(
                icon:
                    Icon(Icons.screen_lock_rotation, color: fg),
                onPressed: _toggleOrientation),
          ),
        ],
      ]),
      // モバイルでは、デスクトップのタブバー・サイドバー・パスバーの機能を
      // 集約したナビゲーションポップアップの行を、別パネルとして重ねるのでは
      // なくこのページ送りパネルの下段として同じガラス背景の中に統合する
      // （2枚のガラスパネルが重なって視認性が悪くなるのを避けるため）
      if (isMobilePlatform) ...[
        Divider(height: 8, color: fg.withValues(alpha: 0.2)),
        SizedBox(
            height: kMobileNavPopupHeight,
            child: MobileNavIconRow(iconColor: fg)),
      ],
    ]);

    final panelHeight = kViewerBottomMenuHeight +
        (isMobilePlatform ? _kMobileNavRowExtraHeight : 0.0);

    // 版画のパネル。影は右・下へはみ出すため、パネル全体はクリップせず中身だけ
    // 角丸でクリップする。左右・下は画面端に接するので、影の分だけ上へ余白を取る
    const radius = BorderRadius.vertical(top: Radius.circular(BlockTheme.radius));
    return RepaintBoundary(
      child: SizedBox(
        height: panelHeight,
        child: Stack(fit: StackFit.expand, children: [
          const PanelBackground(borderRadius: radius),
          ClipRRect(borderRadius: radius, child: content),
        ]),
      ),
    );
  }

  // 本の切り替えは矢印キーの↓(次の本)/↑(前の本)に対応しているため、
  // アイコンもそれに合わせて下向き/上向き矢印にする
  Widget _bookNavIcon({required bool isNext}) {
    return Icon(
      isNext ? Icons.keyboard_arrow_down : Icons.keyboard_arrow_up,
      color: Theme.of(context).colorScheme.onSurface,
      size: 32,
    );
  }

  // タップ1回では縦↔左90度のみをトグルする（最も使う頻度が高い組み合わせ）。
  // 右90度・180度は長押しメニュー([_showOrientationMenu])からのみ選べる
  void _toggleOrientation() {
    final settings = ref.read(settingsProvider);
    final next =
        settings.screenOrientationLock == ScreenOrientationLock.portraitUp
            ? ScreenOrientationLock.landscapeLeft
            : ScreenOrientationLock.portraitUp;
    ref.read(settingsProvider.notifier).state =
        settings.copyWith(screenOrientationLock: next);
  }

  Future<void> _showOrientationMenu(Offset globalPosition) async {
    final loc = AppLocalizations.of(context)!;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final current = ref.read(settingsProvider).screenOrientationLock;
    final selected = await showMenu<ScreenOrientationLock>(
      context: context,
      position: RelativeRect.fromRect(
          globalPosition & const Size(1, 1), Offset.zero & overlay.size),
      items: [
        CheckedPopupMenuItem(
            value: ScreenOrientationLock.portraitUp,
            checked: current == ScreenOrientationLock.portraitUp,
            child: Text(loc.orientationPortrait)),
        CheckedPopupMenuItem(
            value: ScreenOrientationLock.landscapeLeft,
            checked: current == ScreenOrientationLock.landscapeLeft,
            child: Text(loc.orientationLandscapeLeft)),
        CheckedPopupMenuItem(
            value: ScreenOrientationLock.landscapeRight,
            checked: current == ScreenOrientationLock.landscapeRight,
            child: Text(loc.orientationLandscapeRight)),
        CheckedPopupMenuItem(
            value: ScreenOrientationLock.portraitDown,
            checked: current == ScreenOrientationLock.portraitDown,
            child: Text(loc.orientationPortraitDown)),
      ],
    );
    if (selected == null || !mounted) return;
    final settings = ref.read(settingsProvider);
    ref.read(settingsProvider.notifier).state =
        settings.copyWith(screenOrientationLock: selected);
  }

  // タップ位置（ビューア座標）にあるページ内リンクを返す。ズーム/パン中は
  // InteractiveViewerの変換を逆算してシーン座標へ戻し、BoxFit.containで
  // 描画されているページ画像の矩形に対する正規化座標へ変換して照合する
  BookLink? _hitLink(
      Offset local, double width, double height, ReadState state) {
    final aspect = state.pageAspect;
    if (state.links.isEmpty || aspect == null || height <= 0) return null;
    final scene = _transformationController.toScene(local);
    double drawW, drawH;
    if (width / height > aspect) {
      drawH = height;
      drawW = height * aspect;
    } else {
      drawW = width;
      drawH = width / aspect;
    }
    final left = (width - drawW) / 2;
    final top = (height - drawH) / 2;
    final nx = (scene.dx - left) / drawW;
    final ny = (scene.dy - top) / drawH;
    if (nx < 0 || nx > 1 || ny < 0 || ny > 1) return null;
    for (final link in state.links) {
      if (link.rect.contains(Offset(nx, ny))) return link;
    }
    return null;
  }

  void _openLink(BookLink link, ViewerNotifier notifier) {
    final page = link.pageIndex;
    if (page != null) {
      notifier.jumpToPage(page);
    } else if (link.url != null) {
      launchUrl(link.url!, mode: LaunchMode.externalApplication);
    }
  }

  void _showToc(ReadState state, ViewerNotifier notifier) {
    final loc = AppLocalizations.of(context)!;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.7),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(loc.tableOfContents,
                  style: Theme.of(ctx).textTheme.titleMedium),
            ),
            const Divider(height: 1),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: state.toc.length,
                itemBuilder: (_, i) {
                  final e = state.toc[i];
                  return ListTile(
                    dense: true,
                    contentPadding:
                        EdgeInsets.only(left: 16.0 + e.depth * 20, right: 16),
                    title: Text(e.title,
                        maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: Text('${e.pageIndex + 1}'),
                    selected: e.pageIndex == state.currentPage,
                    onTap: () {
                      Navigator.of(ctx).pop();
                      if (notifier.epub != null) {
                        notifier.jumpToEpubToc(i);
                      } else {
                        notifier.jumpToPage(e.pageIndex);
                      }
                      _focusNode.requestFocus();
                    },
                  );
                },
              ),
            ),
          ]),
        ),
      ),
    );
  }

  int? _autoItemAt(Offset global) {
    if (_autoMenuEntry == null) return null;
    for (var i = 0; i < _autoItemKeys.length; i++) {
      final box = _autoItemKeys[i].currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.contains(global)) return i;
    }
    return null;
  }

  void _closeAutoPageMenu() {
    _autoMenuEntry?.remove();
    _autoMenuEntry = null;
    _autoHover.value = null;
  }

  void _applyAutoPageSeconds(int seconds) {
    _closeAutoPageMenu();
    if (!mounted) return;
    final value = seconds.clamp(1, 3600);
    final settings = ref.read(settingsProvider);
    ref.read(settingsProvider.notifier).state =
        settings.copyWith(autoPageSeconds: value);
    final notifier = ref.read(viewerProvider(widget.bookId).notifier);
    notifier.stopAutoPlay();
    notifier.startAutoPlay();
    _focusNode.requestFocus();
  }

  void _showAutoPageMenu(Offset globalPosition) {
    _closeAutoPageMenu();
    final loc = AppLocalizations.of(context)!;
    final overlay = Overlay.of(context);
    final screen = MediaQuery.of(context).size;
    final current = ref.read(settingsProvider).autoPageSeconds;
    if (!_autoTextInitialized) {
      _autoText.text = '$current';
      _autoTextInitialized = true;
    }
    final controller = _autoText;
    const panelWidth = 180.0;
    final left = (globalPosition.dx - panelWidth / 2).clamp(
        8.0, (screen.width - panelWidth - 8).clamp(8.0, double.infinity));
    final bottom = screen.height - globalPosition.dy + 8;

    void submit() {
      final v = int.tryParse(controller.text);
      if (v == null || v < 1) return;
      _applyAutoPageSeconds(v);
    }

    _autoMenuEntry = OverlayEntry(builder: (context) {
      return Stack(children: [
        Positioned.fill(
            child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: _closeAutoPageMenu)),
        Positioned(
          left: left,
          bottom: bottom,
          width: panelWidth,
          child: Material(
            elevation: 0,
            color: Theme.of(context).colorScheme.surfaceContainer,
            shape: BlockShapeBorder(
              borderRadius: BorderRadius.circular(BlockTheme.radius),
              lineColor: BlockTheme.lineColor(Theme.of(context).brightness),
              shadowColor: Theme.of(context).brightness == Brightness.dark
                  ? Theme.of(context).colorScheme.primary
                  : BlockTheme.lineColor(Theme.of(context).brightness),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: ValueListenableBuilder<int?>(
                valueListenable: _autoHover,
                builder: (context, hover, _) =>
                    Column(mainAxisSize: MainAxisSize.min, children: [
                  for (var i = 0; i < _autoPagePresets.length; i++)
                    Container(
                      key: _autoItemKeys[i],
                      height: 36,
                      color:
                          hover == i ? Theme.of(context).highlightColor : null,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(children: [
                        SizedBox(
                            width: 24,
                            child: _autoPagePresets[i] == current
                                ? const Icon(Icons.check, size: 16)
                                : null),
                        Text(loc.autoPageSecondsItem(_autoPagePresets[i])),
                      ]),
                    ),
                  const Divider(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Row(children: [
                      Expanded(
                        child: TextField(
                          controller: controller,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly
                          ],
                          decoration: InputDecoration(
                              isDense: true,
                              suffixText: loc.autoPageSecondsUnit),
                          onSubmitted: (_) => submit(),
                        ),
                      ),
                      // 入力中の秒数が現在有効な値と一致する時だけ強調する
                      ListenableBuilder(
                        listenable: controller,
                        builder: (context, _) {
                          final active =
                              int.tryParse(controller.text) == current;
                          return IconButton(
                              icon: Icon(Icons.check,
                                  color: active
                                      ? Theme.of(context).colorScheme.onSurface
                                      : Theme.of(context)
                                          .colorScheme
                                          .onSurface
                                          .withValues(alpha: 0.35)),
                              onPressed: submit);
                        },
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
          ),
        ),
      ]);
    });
    overlay.insert(_autoMenuEntry!);
  }
}
