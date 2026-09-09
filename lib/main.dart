import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:auto_route/auto_route.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:immich_mobile/constants/constants.dart';
import 'package:immich_mobile/constants/locales.dart';
import 'package:immich_mobile/domain/services/background_worker.service.dart';
import 'package:immich_mobile/extensions/build_context_extensions.dart';
import 'package:immich_mobile/extensions/translate_extensions.dart';
import 'package:immich_mobile/generated/codegen_loader.g.dart';
import 'package:immich_mobile/generated/translations.g.dart';
import 'package:immich_mobile/infrastructure/repositories/network.repository.dart';
import 'package:immich_mobile/pages/common/splash_screen.page.dart';
import 'package:immich_mobile/platform/background_worker_lock_api.g.dart';
import 'package:immich_mobile/providers/app_life_cycle.provider.dart';
import 'package:immich_mobile/providers/asset_viewer/share_intent_upload.provider.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/providers/infrastructure/settings.provider.dart';
import 'package:immich_mobile/providers/infrastructure/platform.provider.dart';
import 'package:immich_mobile/providers/locale_provider.dart';
import 'package:immich_mobile/providers/routes.provider.dart';
import 'package:immich_mobile/providers/theme.provider.dart';
import 'package:immich_mobile/routing/app_navigation_observer.dart';
import 'package:immich_mobile/routing/router.dart';
import 'package:immich_mobile/models/auth/auth_state.model.dart';
import 'package:immich_mobile/providers/auth.provider.dart';
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/entities/store.entity.dart';
import 'package:immich_mobile/infrastructure/local_server/local_api_service.dart';
import 'package:immich_mobile/providers/infrastructure/db.provider.dart';
import 'package:immich_mobile/infrastructure/db/gallery_fts.dart';
import 'package:immich_mobile/infrastructure/db/vector_store.dart';
import 'package:immich_mobile/infrastructure/entities/user.entity.drift.dart';
import 'package:immich_mobile/domain/utils/background_sync.dart';
import 'package:immich_mobile/services/gallery_sync.service.dart';
import 'package:immich_mobile/services/s3/s3_service_provider.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:immich_mobile/services/local_user.dart';
import 'package:immich_mobile/services/deep_link.service.dart';
import 'package:immich_mobile/services/face_vector_hydration.service.dart';
import 'package:immich_mobile/services/s3/s3_service.dart';
import 'package:immich_mobile/services/thumbnail_cache.service.dart';
import 'package:immich_mobile/theme/dynamic_theme.dart';
import 'package:immich_mobile/theme/theme_data.dart';
import 'package:immich_mobile/utils/bootstrap.dart';
import 'package:immich_mobile/utils/cache/widgets_binding.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:immich_mobile/utils/licenses.dart';
import 'package:immich_mobile/utils/migration.dart';
import 'package:immich_mobile/wm_executor.dart';
import 'package:immich_ui/immich_ui.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:logging/logging.dart';
import 'package:timezone/data/latest.dart';

void main() async {
  try {
    ImmichWidgetsBinding();
    unawaited(BackgroundWorkerLockService(BackgroundWorkerLockApi()).lock());
    await EasyLocalization.ensureInitialized();
    final (drift, _) = await Bootstrap.initDomain();

    // Satisfy Store.get() calls in legacy Immich code paths.
    // LocalApiClient intercepts all API calls so these values are never sent over the network.
    await Store.put(StoreKey.serverEndpoint, 'http://localhost/api');
    await Store.put(StoreKey.accessToken, 's3-local');
    await Store.put(StoreKey.serverUrl, 'http://localhost');
    await Store.put(StoreKey.currentUser, kLocalUser);

    // Satisfy the FK constraint on remote_asset_entity.owner_id → user_entity.id
    await drift
        .into(drift.userEntity)
        .insertOnConflictUpdate(
          UserEntityCompanion.insert(id: kLocalUserId, name: kLocalUser.name, email: kLocalUser.email),
        );

    await initApp();
    // Warm-up isolate pool for worker manager
    await workerManagerPatch.init(dynamicSpawning: true, isolatesCount: max(Platform.numberOfProcessors - 1, 5));
    await migrateDatabaseIfNeeded(drift);

    final s3Service = S3Service();
    await s3Service.loadFromStorage();
    S3Service.global = s3Service;

    final documentsDir = await getApplicationDocumentsDirectory();
    ThumbnailCacheService.instance = ThumbnailCacheService(
      cacheDir: Directory(p.join(documentsDir.path, 'thumbcache')),
      s3: s3Service,
    );

    await ensureFts(drift);
    await VectorStore(drift).attachVectors(path: p.join(documentsDir.path, 'face_vectors.sqlite'));
    FaceVectorHydrationService.instance = FaceVectorHydrationService(drift, s3Service);

    final gallerySyncService = GallerySyncService(
      drift,
      s3Service,
      localDbPath: p.join(documentsDir.path, 'immich.sqlite'),
      schedule: const StorePushScheduleStore(),
    );
    GallerySyncService.instance = gallerySyncService;

    print('[main] S3 configured=${s3Service.isConfigured}, documentsPath=${documentsDir.path}');
    if (s3Service.isConfigured) {
      // Resume any sweep a previous app kill interrupted without waiting for
      // the pull's network round-trip; a unioned pull kicks again (no-op if
      // this drain is still running).
      FaceVectorHydrationService.instance!.kick();
      unawaited(_startupPull(gallerySyncService));
    } else {
      print('[main] S3 not configured - skipping pull');
    }

    runApp(
      ProviderScope(
        overrides: [driftProvider.overrideWith(driftOverride(drift)), s3ServiceProvider.overrideWithValue(s3Service)],
        child: const MainWidget(),
      ),
    );
  } catch (error, stack) {
    runApp(BootstrapErrorWidget(error: error.toString(), stack: stack.toString()));
  }
}

/// Runs the startup DB sync without blocking `runApp()`, logging rather than
/// propagating a failure: launching offline or with S3 unreachable is routine,
/// and the app is fully usable from the local DB until the next pull succeeds.
///
/// A `try`/`await` rather than `pull().catchError(...)`: `pull()` returns a
/// [PullOutcome], so a `catchError` handler would have to produce one — and the
/// only PullOutcome it could invent is a lie about what the pull established,
/// which is exactly the confusion [PullOutcome] exists to remove. Before this
/// was a plain function the handler returned nothing at all, which the analyzer
/// flagged (body_might_complete_normally_catch_error) and which threw
/// "The error handler of Future.catchError must return a value of the future's
/// type" into the zone on every failed startup pull.
Future<void> _startupPull(GallerySyncService gallerySyncService) async {
  try {
    await gallerySyncService.pull();
  } catch (e, st) {
    print('[main] pull() top-level error: $e\n$st');
  }
}

Future<void> initApp() async {
  await initializeDateFormatting();

  if (Platform.isAndroid) {
    try {
      await FlutterDisplayMode.setHighRefreshRate();
      dPrint(() => "Enabled high refresh mode");
    } catch (e) {
      dPrint(() => "Error setting high refresh rate: $e");
    }
  }

  await DynamicTheme.fetchSystemPalette();

  final log = Logger("ImmichErrorLogger");

  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    log.severe(
      'FlutterError - Catch all',
      "${details.toString()}\nException: ${details.exception}\nLibrary: ${details.library}\nContext: ${details.context}",
      details.stack,
    );
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    log.severe('PlatformDispatcher - Catch all', error, stack);
    return true;
  };

  initializeTimeZones();

  // Initialize the file downloader
  await FileDownloader().configure(
    // maxConcurrent: 6, maxConcurrentByHost(server):6, maxConcurrentByGroup: 3

    // On Android, if files are larger than 256MB, run in foreground service
    globalConfig: [(Config.holdingQueue, (6, 6, 3)), (Config.runInForegroundIfFileLargerThan, 256)],
  );

  await FileDownloader().trackTasksInGroup(kDownloadGroupLivePhoto, markDownloadedComplete: false);

  unawaited(FileDownloader().trackTasks());

  LicenseRegistry.addLicense(() async* {
    for (final license in nonPubLicenses.entries) {
      yield LicenseEntryWithLineBreaks([license.key], license.value);
    }
  });
}

class ImmichApp extends ConsumerStatefulWidget {
  const ImmichApp({super.key});

  @override
  ImmichAppState createState() => ImmichAppState();
}

class ImmichAppState extends ConsumerState<ImmichApp> with WidgetsBindingObserver {
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        dPrint(() => "[APP STATE] resumed");
        ref.read(appStateProvider.notifier).handleAppResume();
        break;
      case AppLifecycleState.inactive:
        dPrint(() => "[APP STATE] inactive");
        ref.read(appStateProvider.notifier).handleAppInactivity();
        break;
      case AppLifecycleState.paused:
        dPrint(() => "[APP STATE] paused");
        ref.read(appStateProvider.notifier).handleAppPause();
        break;
      case AppLifecycleState.detached:
        dPrint(() => "[APP STATE] detached");
        ref.read(appStateProvider.notifier).handleAppDetached();
        break;
      case AppLifecycleState.hidden:
        dPrint(() => "[APP STATE] hidden");
        ref.read(appStateProvider.notifier).handleAppHidden();
        break;
    }
  }

  Future<void> initApp() async {
    WidgetsBinding.instance.addObserver(this);

    // Draw the app from edge to edge
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));

    // Sets the navigation bar color
    SystemUiOverlayStyle overlayStyle = const SystemUiOverlayStyle(systemNavigationBarColor: Colors.transparent);
    if (Platform.isAndroid) {
      // Android 8 does not support transparent app bars
      final info = await DeviceInfoPlugin().androidInfo;
      if (info.version.sdkInt <= 26) {
        overlayStyle = context.isDarkTheme ? SystemUiOverlayStyle.dark : SystemUiOverlayStyle.light;
      }
    }
    SystemChrome.setSystemUIOverlayStyle(overlayStyle);

    await FlutterLocalNotificationsPlugin().initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/notification_icon'),
        iOS: DarwinInitializationSettings(),
      ),
    );
  }

  Future<DeepLink> _deepLinkBuilder(PlatformDeepLink deepLink) async {
    final deepLinkHandler = ref.read(deepLinkServiceProvider);
    final currentRouteName = ref.read(currentRouteNameProvider.notifier).state;

    final isColdStart = currentRouteName == null || currentRouteName == SplashScreenRoute.name;

    PageRouteInfo? route;
    if (deepLink.uri.scheme == "immich") {
      route = await deepLinkHandler.handleScheme(deepLink, ref);
    } else if (deepLink.uri.host == "my.immich.app") {
      route = await deepLinkHandler.handleMyImmichApp(deepLink, ref);
    } else {
      return DeepLink.path(deepLink.path);
    }

    if (route == null) {
      return isColdStart ? DeepLink.defaultPath : DeepLink.none;
    }

    // We need to replace the route if the destination is the current route
    if (!isColdStart) {
      unawaited(
        ref.read(appRouterProvider).pushAndPopUntil(route, predicate: (r) => r.settings.name != route!.routeName),
      );
      return DeepLink.none;
    }

    return DeepLink([
      // we need something to segue back to if the app was cold started
      if (isColdStart) const TabShellRoute(children: [MainTimelineRoute()]),
      route,
    ]);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    Intl.defaultLocale = context.locale.toLanguageTag();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      configureFileDownloaderNotifications();
    });
  }

  @override
  initState() {
    super.initState();
    initApp().then((_) => dPrint(() => "App Init Completed"));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // needs to be delayed so that EasyLocalization is working
      ref.read(backgroundWorkerFgServiceProvider).enable();
      ref.read(backgroundWorkerFgServiceProvider).configure();
      if (Platform.isAndroid) {
        ref
            .read(backgroundWorkerFgServiceProvider)
            .saveNotificationMessage(
              LocaleKeys.uploading_media.tr(),
              LocaleKeys.backup_background_service_default_notification.tr(),
            );
      }
    });

    ref.read(shareIntentUploadProvider.notifier).init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void reassemble() {
    if (kDebugMode) {
      NetworkRepository.init();
    }
    super.reassemble();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(appRouterProvider);
    final immichTheme = ref.watch(immichThemeProvider);

    return ProviderScope(
      overrides: [localeProvider.overrideWithValue(context.locale)],
      child: MaterialApp.router(
        title: 'Immich',
        debugShowCheckedModeBanner: true,
        localizationsDelegates: context.localizationDelegates,
        supportedLocales: context.supportedLocales,
        locale: context.locale,
        themeMode: ref.watch(appConfigProvider.select((config) => config.theme.mode)),
        darkTheme: getThemeData(colorScheme: immichTheme.dark, locale: context.locale),
        theme: getThemeData(colorScheme: immichTheme.light, locale: context.locale),
        builder: (context, child) => ImmichTranslationProvider(
          translations: ImmichTranslations(
            submit: "submit".t(context: context),
            password: "password".t(context: context),
          ),
          child: ImmichThemeProvider(colorScheme: context.colorScheme, child: child!),
        ),
        routerConfig: router.config(
          deepLinkBuilder: _deepLinkBuilder,
          navigatorObservers: () => [AppNavigationObserver(ref: ref)],
        ),
      ),
    );
  }
}

class MainWidget extends StatelessWidget {
  const MainWidget({super.key});

  @override
  Widget build(BuildContext context) {
    return EasyLocalization(
      supportedLocales: locales.values.toList(),
      path: translationsPath,
      useFallbackTranslations: true,
      fallbackLocale: locales.values.first,
      assetLoader: const CodegenLoader(),
      child: const ImmichApp(),
    );
  }
}
