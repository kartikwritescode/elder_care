import 'package:elder_care/app/utils/app_snackbar.dart';
import 'package:elder_care/core/bindings/bindings.dart';
import 'package:elder_care/core/config/app_config.dart';
import 'package:elder_care/core/services/app_logger.dart';
import 'package:elder_care/core/services/crash_reporter.dart';
import 'package:elder_care/modules/auth/controllers/auth_controller.dart';
import 'package:elder_care/modules/splash/views/splash_screen.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'core/app_lifecycle_handler.dart';
import 'core/services/cache_service.dart';
import 'core/services/notification_service.dart';
import 'firebase_options.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppLogger.installReleaseDebugPrintGuard();

  await Firebase.initializeApp(
    options: DefaultFirebaseOptions.currentPlatform,
  );

  await CrashReporter.init();

  AppConfig.assertSafeEnvironment();
  await Supabase.initialize(
    url: AppConfig.supabaseUrl,
    anonKey: AppConfig.supabaseAnonKey,
  );
  AuthController.installEarlyAuthErrorGuard(Supabase.instance.client);

  // Initialize Local Cache Service
  await CacheService.instance.init();

  // Initialize Notifications without ambushing users with a cold-launch OS
  // permission dialog before they sign in and see why alerts matter (A11Y-09).
  await NotificationService.init(requestPermissionOnInit: false);

  // Attach lifecycle observer only after Firebase, Supabase, and notifications
  // are ready so an early startup `resumed` event cannot hit uninitialized SDKs.
  WidgetsBinding.instance.addObserver(AppLifecycleHandler());

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light, // iOS
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return GetMaterialApp(
      title: 'Elder Care',
      scaffoldMessengerKey: AppSnackbar.messengerKey,
      initialBinding: InitialBinding(),
      theme: ThemeData(
        useMaterial3: true,
      ),
      debugShowCheckedModeBanner: false,
      home: const SplashScreen(),
    );
  }
}
