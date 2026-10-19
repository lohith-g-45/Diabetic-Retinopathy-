# R8 / ProGuard rules for the RELEASE build (see docs/release_notes.md).
#
# Flutter's own rules, Firebase's, AndroidX's and the plugins' consumer rules are applied automatically.
# What is listed here is what the app needs on top of them.

# --- TensorFlow Lite (tflite_flutter) -------------------------------------------------------------
# The interpreter and its delegates are reached from native code and by reflection.
-keep class org.tensorflow.lite.** { *; }
-keepclassmembers class org.tensorflow.lite.** { *; }
# The GPU delegate is deliberately excluded from this app (see build.gradle.kts: it clashes with the CPU
# AARs). Code that mentions it must not stop the build.
-dontwarn org.tensorflow.lite.gpu.**
-dontwarn com.google.ai.edge.litert.**

# --- SQLCipher (sqflite_sqlcipher) -----------------------------------------------------------------
# JNI looks these classes up by name.
-keep class net.zetetic.database.** { *; }
-keepclassmembers class net.zetetic.database.** { *; }
-keep class com.davidmartos96.sqflite_sqlcipher.** { *; }

# --- flutter_secure_storage (Android Keystore) ---------------------------------------------------
-keep class com.it_nomads.fluttersecurestorage.** { *; }

# --- Play Core (referenced by the Flutter engine for deferred components; the app does not use it) --
-dontwarn com.google.android.play.core.**

# --- Keep readable stack traces in crash reports from the Play Console, if the app is ever published -
-keepattributes SourceFile,LineNumberTable
-renamesourcefileattribute SourceFile
