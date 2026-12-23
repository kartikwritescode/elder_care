# Flutter wrapper & embedding
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**

# ElderCare native Android components (invoked via Manifest / MethodChannel / PendingIntent / WorkManager)
-keep class com.eldercare.app.MainActivity { *; }
-keep class com.eldercare.app.AlarmActivity { *; }
-keep class com.eldercare.app.AlarmService { *; }
-keep class com.eldercare.app.AlarmReceiver { *; }
-keep class com.eldercare.app.AlarmBootReceiver { *; }
-keep class com.eldercare.app.AlarmScheduler { *; }
-keep class com.eldercare.app.AlarmSyncHelper { *; }
-keep class com.eldercare.app.GeofenceBroadcastReceiver { *; }
-keep class com.eldercare.app.GeofenceManager { *; }
-keep class com.eldercare.app.GeofencePrefs { *; }
-keep class com.eldercare.app.GeofenceConfig { *; }
-keep class com.eldercare.app.SupabaseAuthContext { *; }
-keep class com.eldercare.app.HeartbeatWorker { *; }
-keep class com.eldercare.app.MyFirebaseMessagingService { *; }

# Strip verbose/debug/info Android Log calls in release builds (REL-12 PII hygiene)
-assumenosideeffects class android.util.Log {
    public static boolean isLoggable(java.lang.String, int);
    public static int v(...);
    public static int d(...);
    public static int i(...);
}

# Firebase Messaging, Crashlytics & Google Play Services
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod,SourceFile,LineNumberTable
-keep class com.google.firebase.** { *; }
-keep class com.google.android.gms.location.** { *; }
-dontwarn com.google.firebase.**
-dontwarn com.google.android.gms.**

# AndroidX Security Crypto / Tink (EncryptedSharedPreferences)
-keep class androidx.security.crypto.** { *; }
-keep class com.google.crypto.tink.** { *; }
-dontwarn com.google.crypto.tink.**
-dontwarn com.google.errorprone.annotations.**
-dontwarn javax.annotation.**

# Preserve Kotlin metadata & coroutine / reflection classes
-keep class kotlin.Metadata { *; }
-dontwarn kotlin.**
