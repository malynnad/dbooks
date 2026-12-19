import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';

import 'app_ui.dart';
import 'app_interactions.dart';
import 'app_window_insets.dart';
import 'app_licenses.dart';
import 'app_repository.dart';
import 'catalog.dart';
import 'legacy_wenku_repository.dart';
import 'library_state.dart';
import 'local_platform.dart';
import 'local_series_actions.dart';
import 'native_effects.dart';
import 'offline_repository.dart';
import 'pages.dart';
import 'performance_preferences.dart';
import 'haptic_preferences.dart';
import 'touch_sampling.dart';
import 'reader_handoff_navigation.dart';
import 'reader_illustrations.dart';
import 'app_palette.dart';
import 'book_open_monitor.dart';

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  registerAppLicenses();
  TouchSamplingPolicy(binding);
  // Do not hold the first frame while Android is applying window insets.
  unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
  final state = await LibraryState.load();
  if (state.appPalette.source == AppPaletteSource.system ||
      !state.appPalette.themedIcon) {
    await state.refreshSystemPalette();
  }
  if (chineseLocale(
        state.language.locale ?? binding.platformDispatcher.locale,
      ).countryCode !=
      'CN') {
    await ChineseText.prepare();
  }
  await state.loadFonts();
  if (state.performance.needsRuntimeEffects) await NativeEffects.prepare();
  final brightness = switch (state.theme) {
    ThemeMode.light => Brightness.light,
    ThemeMode.dark => Brightness.dark,
    ThemeMode.system =>
      WidgetsBinding.instance.platformDispatcher.platformBrightness,
  };
  SystemChrome.setSystemUIOverlayStyle(novelSystemUiStyle(brightness));
  // Windows 版只使用本地书库。在线书源仅作为 repository 接口的占位实现，
  // 本地阅读链路不会向它发起任何请求，也不初始化账号、云同步或网络监听。
  final repository = await openApplicationLibrary(
    remote: const LegacyWenkuRepository(),
  );
  ReaderIllustrationCache.shared.offlineReader =
      repository.cache.readIllustration;
  if (repository.local != null) {
    await reconcileLocalSeries(repository.local!, state);
  }
  runApp(NovelApp(state: state, repository: repository));
}

class NovelApp extends StatefulWidget {
  const NovelApp({
    super.key,
    required this.state,
    required this.repository,
  });

  final LibraryState state;
  final NovelRepository repository;
  @override
  State<NovelApp> createState() => _NovelAppState();
}

class _NovelAppState extends State<NovelApp> with WidgetsBindingObserver {
  LibraryState get state => widget.state;
  NovelRepository get repository => widget.repository;
  final _navigator = GlobalKey<NavigatorState>();
  final _home = GlobalKey<HomeShellState>();
  final _readerHandoff = ReaderHandoffNavigation();
  late String _lastTypeface = state.appFontId;
  Locale _systemLocale = chineseLocale(
    WidgetsBinding.instance.platformDispatcher.locale,
  );
  bool _startupReadingConsumed = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    state.settingsChanges.addListener(_orientationChanged);
    _orientationChanged();
    _startupReadingConsumed = !state.openRecentOnLaunch;
    if (!_startupReadingConsumed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _startupReadingConsumed = true;
        _openStartupReading();
      });
    }
  }

  void _initialBookInboxSettled(bool hadRequest) {
    if (_startupReadingConsumed) return;
    if (hadRequest) {
      // A system file-open is the user's explicit launch destination.
      _startupReadingConsumed = true;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _startupReadingConsumed) return;
      _startupReadingConsumed = true;
      _openStartupReading();
    });
  }

  void _openStartupReading() {
    if (!state.openRecentOnLaunch) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    final id = state.readingHistoryIds.firstOrNull;
    if (id == null) return;
    final book =
        state.cachedNovel(id) ??
        Novel(
          id: id,
          title: '书籍 $id',
          author: '',
          genre: '',
          summary: '',
          colors: const [Colors.grey, Colors.black],
        );
    unawaited(
      pushNovelPage<void>(
        _navigator.currentState!.overlay!.context,
        ReaderLoaderPage(novel: book, state: state, repository: repository),
        reduceMotion: state.reduceMotion,
        slot: ('startup-reading', id),
      ),
    );
  }

  void _bookOpenRequested() {
    _startupReadingConsumed = true;
  }

  bool? _portraitApplied;
  void _orientationChanged() {
    if (!LocalPlatform.readerAppearance) return;
    final force = state.forcePortrait;
    if (_portraitApplied == force) return;
    _portraitApplied = force;
    unawaited(
      SystemChrome.setPreferredOrientations(
        force
            ? [DeviceOrientation.portraitUp]
            // Flutter-OH maps an empty list to UNSPECIFIED, which leaves the
            // main window portrait. All four enables system-lock-aware rotation.
            : LocalPlatform.harmony
            ? DeviceOrientation.values
            : [],
      ),
    );
  }

  @override
  void didUpdateWidget(NovelApp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != state) {
      _startupReadingConsumed = true;
      oldWidget.state.settingsChanges.removeListener(_orientationChanged);
      state.settingsChanges.addListener(_orientationChanged);
      _portraitApplied = null;
      _orientationChanged();
    }
  }

  Future<void> _openLocalBook(Novel book) async {
    final position =
        state.positionFor(book.id) ??
        ReadingPosition(
          chapter: 0,
          chapterId: book.chapters.firstOrNull?.id ?? 0,
          offset: 0,
          fraction: 0,
          fontSize: state.readerFontSizeFor(book.id),
          width: 0,
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        );
    await _readerHandoff.open(
      bookId: book.id,
      position: position,
      page: ReaderPage(
        novel: book,
        state: state,
        repository: repository,
        initialChapter: position.chapter,
        initialPosition: position,
        directEntry: true,
      ),
      reduceMotion: state.reduceMotion,
    );
  }

  @override
  Future<void> didChangeLocales(List<Locale>? locales) async {
    final ticket = ++_localeRequest;
    final next = chineseLocale(locales?.firstOrNull);
    if (state.language == AppLanguage.system && next.countryCode != 'CN') {
      await ChineseText.prepare();
    }
    if (mounted && ticket == _localeRequest) {
      setState(() => _systemLocale = next);
    }
  }

  int _localeRequest = 0;

  Object? _themeKey;
  final _themes = <Brightness, ThemeData>{};
  ThemeData _theme(Brightness brightness) {
    final key = (
      defaultTargetPlatform,
      state.appFontId,
      state.appPalette.source,
      state.appPalette.seed,
      state.systemTonalColors?.signature,
    );
    if (_themeKey != key) {
      _themeKey = key;
      _themes.clear();
    }
    return _themes.putIfAbsent(
      brightness,
      () => novelTheme(
        brightness,
        fontFamily: state.appFontFamily,
        palette: state.appPalette,
        systemColors: state.systemTonalColors,
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState lifecycle) {
    if (lifecycle == AppLifecycleState.resumed &&
        state.appPalette.source == AppPaletteSource.system) {
      unawaited(state.refreshSystemPalette());
    }
  }

  @override
  void dispose() {
    state.settingsChanges.removeListener(_orientationChanged);
    WidgetsBinding.instance.removeObserver(this);
    _readerHandoff.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: state.applicationChanges,
      builder: (context, child) {
        final typefaceChanged = _lastTypeface != state.appFontId;
        _lastTypeface = state.appFontId;
        return MaterialApp(
          navigatorKey: _navigator,
          title: 'dbooks',
          locale: state.language.locale ?? _systemLocale,
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('zh', 'HK'),
            Locale('zh', 'TW'),
          ],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          localeResolutionCallback: (locale, _) =>
              chineseLocale(state.language.locale ?? locale),
          navigatorObservers: [_readerHandoff],
          debugShowCheckedModeBanner: false,
          scrollBehavior: const NovelScrollBehavior(),
          theme: _theme(Brightness.light),
          darkTheme: _theme(Brightness.dark),
          themeMode: state.theme,
          themeAnimationDuration:
              typefaceChanged ||
                  state.effectiveReduceMotion ||
                  (MediaQuery.maybeOf(context)?.disableAnimations ?? false)
              ? Duration.zero
              : NovelMotion.enter,
          themeAnimationCurve: NovelMotion.ease,
          builder: (context, child) => AppWindowInsets(
            child: Builder(
              builder: (context) {
                final media = MediaQuery.of(context);
                final content = PerformanceScope(
                  preferences: state.performance,
                  explicitReduceMotion:
                      media.disableAnimations || state.reduceMotion,
                  child: MediaQuery(
                    data: media.copyWith(
                      disableAnimations:
                          media.disableAnimations ||
                          state.effectiveReduceMotion,
                    ),
                    child: AnnotatedRegion<SystemUiOverlayStyle>(
                      value: novelSystemUiStyle(Theme.of(context).brightness),
                      child: AnimatedBuilder(
                        animation: state.glassChanges,
                        child: child,
                          builder: (context, child) => GlassAppearance(
                            blur: state.glassBlur,
                            opacity: state.glassOpacity,
                            child: ReaderHandoffScope(
                              navigation: _readerHandoff,
                              child: child!,
                            ),
                          ),
                      ),
                    ),
                  ),
                );
                return HapticScope(
                  preferences: state.haptics,
                  child: content,
                );
              },
            ),
          ),
          // Match detail routes from the first page onward. Mixing Material's
          // root route with Cupertino detail routes inserts/removes a delegated
          // transition wrapper and reparents the entire retained home subtree.
          // Keep Navigator's default initial-route/deep-link fallback logic.
          onGenerateRoute: (settings) =>
              settings.name == Navigator.defaultRouteName
              ? softRoute<void>(
                  Builder(
                    builder: (context) {
                      // A newly attached Android surface can report a zero-sized view.
                      // Do not create a glass geometry texture until metrics are ready.
                      if (MediaQuery.sizeOf(context).isEmpty) {
                        return const SizedBox.shrink();
                      }
                      final home = RepaintBoundary(
                        child: HomeShell(
                          key: _home,
                          state: state,
                          repository: repository,
                        ),
                      );
                      final repo = repository;
                      if (LocalPlatform.fileActions &&
                          repo is OfflineNovelRepository &&
                          repo.local != null) {
                        return BookOpenMonitor(
                          books: repo.local!,
                          library: state,
                          onOpen: _openLocalBook,
                          onInitialInboxSettled: _initialBookInboxSettled,
                          onOpenRequested: _bookOpenRequested,
                          child: home,
                        );
                      }
                      _initialBookInboxSettled(false);
                      return home;
                    },
                  ),
                  settings: settings,
                )
              : null,
        );
      },
    );
  }
}
