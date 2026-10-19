import java.util.Properties

plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// ---------------------------------------------------------------------------
// Release signing. The keystore and its passwords live ONLY on the owner's PC:
// android/key.properties (git-ignored) with storeFile, storePassword, keyAlias, keyPassword.
// docs/release_notes.md says how to create them. If the file is missing or incomplete the release build
// is signed with the DEBUG key so that `flutter build apk --release` still works - and a loud warning is
// printed. A debug-signed "release" APK must never be distributed.
// ---------------------------------------------------------------------------
val keystorePropertiesFile = rootProject.file("key.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) keystorePropertiesFile.inputStream().use { load(it) }
}
val releaseKeyProperties = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")

// storeFile may be written relative to the android/ folder or to android/app/, or as an absolute path
val releaseStoreFile: File? = keystoreProperties.getProperty("storeFile")?.takeIf { it.isNotBlank() }?.let { path ->
    listOf(File(path), rootProject.file(path), file(path)).firstOrNull { it.isFile }
}
val hasReleaseKey = keystorePropertiesFile.exists() &&
    releaseKeyProperties.all { !keystoreProperties.getProperty(it).isNullOrBlank() } &&
    releaseStoreFile != null

if (!hasReleaseKey && gradle.startParameter.taskNames.any { it.contains("release", ignoreCase = true) || it.contains("bundle", ignoreCase = true) }) {
    // stderr, not logger.warn: `flutter build` hides ordinary Gradle log lines but shows error output
    System.err.println(
        """
        |
        |*************************************************************************************
        |  WARNING: this RELEASE build is signed with the DEBUG key.
        |  android/key.properties was not found (or is incomplete, or its keystore file is missing).
        |  The APK installs and runs, but it is NOT suitable for distribution.
        |  See docs/release_notes.md to create your own keystore.
        |*************************************************************************************
        |
        """.trimMargin(),
    )
}

android {
    namespace = "io.github.lohithg45.drscreening"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "io.github.lohithg45.drscreening"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = releaseStoreFile
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseKey) signingConfigs.getByName("release") else signingConfigs.getByName("debug")

            // R8: shrink and obfuscate the Java/Kotlin code, remove unused resources. The keep rules that
            // TensorFlow Lite, SQLCipher and the plugins need are in proguard-rules.pro.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// tflite_flutter pulls in both the CPU (tensorflow-lite) and GPU-delegate
// (tensorflow-lite-gpu) AARs, which share the same internal Android
// namespace (org.tensorflow.lite) and fail AGP's manifest merge as
// duplicates. We only need plain CPU inference for this model, so drop the
// GPU delegate entirely rather than fight the namespace collision.
configurations.all {
    exclude(group = "org.tensorflow", module = "tensorflow-lite-gpu")
    exclude(group = "org.tensorflow", module = "tensorflow-lite-api")
}
