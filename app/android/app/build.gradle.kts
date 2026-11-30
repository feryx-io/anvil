plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

/** A build value from `-P` or the environment. */
fun buildValue(name: String): String? =
    (project.findProperty(name) as String?)?.takeIf { it.isNotEmpty() }
        ?: System.getenv(name)?.takeIf { it.isNotEmpty() }

fun requiredValue(name: String): String =
    buildValue(name) ?: throw GradleException("$name is needed with ANVIL_FCM_APP_ID")

android {
    namespace = "com.thevoiceguy.anvil"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications uses java.time on older Androids.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.thevoiceguy.anvil"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Android 8.0: the app's calls are self-managed Telecom calls
        // (ConnectionService), which need it.
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // The Firebase project FCP pushes through (FCP's docs/PUSH.md), as
        // the values google-services.json would give: from the environment
        // or `-P` at build time, so no project is kept in the repository.
        // Without them the app builds with push off.
        val fcmAppId = buildValue("ANVIL_FCM_APP_ID")
        if (fcmAppId != null) {
            resValue("string", "google_app_id", fcmAppId)
            resValue("string", "gcm_defaultSenderId", requiredValue("ANVIL_FCM_SENDER_ID"))
            resValue("string", "google_api_key", requiredValue("ANVIL_FCM_API_KEY"))
            resValue("string", "project_id", requiredValue("ANVIL_FCM_PROJECT_ID"))
        }
    }

    buildFeatures {
        resValues = true
    }

    // The release key (a PKCS12 keystore) from the environment or `-P`:
    // the release workflow decodes ANDROID_KEYSTORE_BASE64 to a file and
    // names it. Without one, as in a pull request or `flutter run
    // --release`, the release build is signed with the debug key, which no
    // published APK may be: an installed app takes updates only under the
    // key it was installed with.
    val releaseKeystore = buildValue("ANVIL_ANDROID_KEYSTORE")
    signingConfigs {
        if (releaseKeystore != null) {
            create("release") {
                storeFile = file(releaseKeystore)
                storeType = "pkcs12"
                storePassword = buildValue("ANVIL_ANDROID_KEYSTORE_PASSWORD")
                    ?: throw GradleException("ANVIL_ANDROID_KEYSTORE_PASSWORD is needed with ANVIL_ANDROID_KEYSTORE")
                keyAlias = buildValue("ANVIL_ANDROID_KEY_ALIAS") ?: "anvil"
                keyPassword = buildValue("ANVIL_ANDROID_KEY_PASSWORD") ?: storePassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (releaseKeystore != null) "release" else "debug")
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

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    // NotificationCompat.CallStyle and ServiceCompat for the call's
    // notification and service (CallService.kt).
    implementation("androidx.core:core:1.13.1")
    // FCP's pushes (Push.kt).
    implementation(platform("com.google.firebase:firebase-bom:34.19.0"))
    implementation("com.google.firebase:firebase-messaging")
}
