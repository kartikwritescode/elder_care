import '../../app/utils/constants.dart';

/// Environment-aware runtime configuration (REL-15, REL-16).
///
/// Build flavors / staging / production can override any value via:
///   flutter build appbundle --release \
///     --dart-define-from-file=env/prod.json
///
/// Local development without `--dart-define` falls back to `constants.dart`.
class AppConfig {
  AppConfig._();

  static const String appEnv = String.fromEnvironment(
    'APP_ENV',
    defaultValue: 'prod',
  );

  static const String supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: constants.supabaseUrl,
  );

  static const String supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: constants.supabaseKey,
  );

  static const String cloudName = String.fromEnvironment(
    'CLOUDINARY_CLOUD_NAME',
    defaultValue: constants.cloudName,
  );

  static const String supportEmail = String.fromEnvironment(
    'SUPPORT_EMAIL',
    defaultValue: 'work.kartikkumar@gmail.com',
  );

  static const String privacyPolicyUrl = String.fromEnvironment(
    'PRIVACY_POLICY_URL',
    defaultValue: 'https://eldercare.app/legal/privacy.html',
  );

  static const String dataDeletionUrl = String.fromEnvironment(
    'DATA_DELETION_URL',
    defaultValue: 'https://eldercare.app/legal/data-deletion.html',
  );

  static const String playStoreUrl = String.fromEnvironment(
    'PLAY_STORE_URL',
    defaultValue:
        'https://play.google.com/store/apps/details?id=com.eldercare.app',
  );

  static const String emergencyNumber = String.fromEnvironment(
    'EMERGENCY_NUMBER',
    defaultValue: '112',
  );

  static bool get isStaging => appEnv.toLowerCase() == 'staging';
  static bool get isDev => appEnv.toLowerCase() == 'dev';

  static const bool _hasSupabaseUrlOverride = bool.hasEnvironment('SUPABASE_URL');
  static const bool _hasSupabaseAnonOverride =
      bool.hasEnvironment('SUPABASE_ANON_KEY');

  /// Prevents staging/dev builds from silently pointing at production Supabase.
  static void assertSafeEnvironment() {
    if ((isStaging || isDev) &&
        (!_hasSupabaseUrlOverride || !_hasSupabaseAnonOverride)) {
      throw StateError(
        'APP_ENV=$appEnv requires explicit --dart-define SUPABASE_URL and '
        'SUPABASE_ANON_KEY overrides so non-prod builds never hit production.',
      );
    }
  }
}
