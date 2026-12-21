# Flutter wrapper & embedding
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.** { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.** { *; }
-keep class io.flutter.plugins.** { *; }
-dontwarn io.flutter.embedding.**

# ElderCare native Android components (invoked via Manifest / MethodChannel / PendingIntent)
-keep class com.example.elder_care.MainActivity { *; }
-keep class com.example.elder_care.AlarmActivity { *; }
-keep class com.example.elder_care.AlarmService { *; }
-keep class com.example.elder_care.AlarmReceiver { *; }
-keep class com.example.elder_care.AlarmBootReceiver { *; }
-keep class com.example.elder_care.AlarmScheduler { *; }
-keep class com.example.elder_care.GeofenceBroadcastReceiver { *; }
-keep class com.example.elder_care.GeofenceManager { *; }
-keep class com.example.elder_care.GeofencePrefs { *; }
-keep class com.example.elder_care.GeofenceConfig { *; }
-keep class com.example.elder_care.SupabaseAuthContext { *; }
-keep class com.example.elder_care.MyFirebaseMessagingService { *; }

# Firebase Messaging & Google Play Services
-keepattributes *Annotation*,Signature,InnerClasses,EnclosingMethod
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
