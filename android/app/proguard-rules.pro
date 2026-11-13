# Flutter specific rules
-keep class io.flutter.** { *; }
-keep class com.looksee.app.** { *; }

# Flutter 新版插件使用 Pigeon + JNI 按原始 JVM 签名反射调用 Android 方法。
# R8 默认会把 kotlin.coroutines.Continuation 混淆成单字母类，导致
# shared_preferences 等插件的 suspend 方法在 release 包中报 NoSuchMethodError。
-keep,includedescriptorclasses class io.flutter.plugins.** { *; }
-keep class kotlin.coroutines.** { *; }
-keep class kotlinx.coroutines.** { *; }

# Kotlin Result 是 inline/value class，R8 在没有显式引用时会把
# kotlin/Result 整个类删掉；shared_preferences / 协程插件的 suspend 方法
# 运行时会通过 JNI 找它，release 包报：
#   ClassNotFoundException: Didn't find class "kotlin/Result"
# 必须保留类本身和它的伴生对象。
-keep class kotlin.Result { *; }
-keep class kotlin.Result$* { *; }
-keepclassmembers class kotlin.Result { *; }

# Drift database
-keep class ** extends drift.GeneratedDatabase { *; }

# Keep Kotlin metadata
-keepattributes *Annotation*
-keepattributes Signature

# Google Play Core (for Flutter deferred components)
-dontwarn com.google.android.play.core.splitcompat.SplitCompatApplication
-dontwarn com.google.android.play.core.splitinstall.SplitInstallException
-dontwarn com.google.android.play.core.splitinstall.SplitInstallManager
-dontwarn com.google.android.play.core.splitinstall.SplitInstallManagerFactory
-dontwarn com.google.android.play.core.splitinstall.SplitInstallRequest$Builder
-dontwarn com.google.android.play.core.splitinstall.SplitInstallRequest
-dontwarn com.google.android.play.core.splitinstall.SplitInstallSessionState
-dontwarn com.google.android.play.core.splitinstall.SplitInstallStateUpdatedListener
-dontwarn com.google.android.play.core.tasks.OnFailureListener
-dontwarn com.google.android.play.core.tasks.OnSuccessListener
-dontwarn com.google.android.play.core.tasks.Task
