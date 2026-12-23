import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'modules/splash/views/loading_showcase_screen.dart';

/// Standalone preview entry point to inspect all ElderCare loading designs
/// immediately without initializing auth, Firebase, or Supabase.
///
/// Launch with: `flutter run -t lib/preview_loaders.dart`
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
      statusBarBrightness: Brightness.light,
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );
  runApp(const _LoaderPreviewApp());
}

class _LoaderPreviewApp extends StatelessWidget {
  const _LoaderPreviewApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ElderCare Loading Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(useMaterial3: true),
      home: const LoadingShowcaseScreen(showBackButton: false),
    );
  }
}
