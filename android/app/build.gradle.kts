import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
    id("com.google.firebase.crashlytics")
}

// Optional release signing credentials loaded from android/key.properties
// or environment variables (never commit keystores or key.properties).
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

fun signingProp(propKey: String, envKey: String): String? =
    keystoreProperties.getProperty(propKey)?.takeIf { it.isNotBlank() }
        ?: System.getenv(envKey)?.takeIf { it.isNotBlank() }

val releaseStorePath = signingProp("storeFile", "KEYSTORE_PATH")
val releaseStorePassword = signingProp("storePassword", "KEYSTORE_PASSWORD")
val releaseKeyAlias = signingProp("keyAlias", "KEY_ALIAS")
val releaseKeyPassword = signingProp("keyPassword", "KEY_PASSWORD")
val hasReleaseSigning = !releaseStorePath.isNullOrBlank() &&
    !releaseStorePassword.isNullOrBlank() &&
    !releaseKeyAlias.isNullOrBlank() &&
    !releaseKeyPassword.isNullOrBlank() &&
    file(releaseStorePath).exists()

android {
    namespace = "com.eldercare.app"
    compileSdk = 36
    ndkVersion = "27.0.12077973"

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11

        // Enabling core library desugaring
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_11.toString()
    }

    defaultConfig {
        applicationId = "com.eldercare.app"
        minSdk = 26
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            debugSymbolLevel = "FULL"
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStorePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            val isBundleReleaseRequested = gradle.startParameter.taskNames.any {
                it.contains("bundleRelease", ignoreCase = true)
            }
            val isReleaseTaskRequested = gradle.startParameter.taskNames.any {
                it.contains("release", ignoreCase = true)
            }
            val requireReleaseSigning =
                isBundleReleaseRequested ||
                    project.findProperty("requireReleaseSigning")?.toString()?.toBoolean() == true ||
                    System.getenv("CI")?.equals("true", ignoreCase = true) == true
            val allowDebugSigning =
                !requireReleaseSigning &&
                    project.findProperty("allowDebugSigning")?.toString()?.toBoolean() == true
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else if (allowDebugSigning) {
                logger.warn(
                    "WARNING: allowDebugSigning=true passed — using debug signing config for LOCAL testing only."
                )
                signingConfigs.getByName("debug")
            } else if (isReleaseTaskRequested) {
                throw GradleException(
                    "Release signing credentials required (android/key.properties or KEYSTORE_* env vars). " +
                        "Pass -PallowDebugSigning=true only for local throwaway builds."
                )
            } else {
                // Allow debug/unit-test/lint tasks to configure without release signing credentials.
                null
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }
}

dependencies {

    // for push notifications & crash reporting
    implementation(platform("com.google.firebase:firebase-bom:34.8.0"))
    implementation("com.google.firebase:firebase-messaging")
    implementation("com.google.firebase:firebase-crashlytics")

    // Native Android GeofencingClient (event-driven background Safe Zone detection)
    implementation("com.google.android.gms:play-services-location:21.3.0")

    // EncryptedSharedPreferences for native background auth tokens
    implementation("androidx.security:security-crypto:1.1.0")

    // WorkManager for low-battery Option B periodic heartbeat (battery, last location, offline queue flush)
    implementation("androidx.work:work-runtime-ktx:2.10.1")

    // Existing
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")
    implementation("androidx.appcompat:appcompat:1.7.1")

    // Native JVM unit tests
    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
}


flutter {
    source = "../.."
}
