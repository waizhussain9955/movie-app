import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

// Captured below so the release-task guard at the bottom of this
// file can check it without re-reading the signing config.
var releaseStoreFile: java.io.File? = null

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "com.waiz.streammax"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.waiz.streammax"
        minSdk = 24
        targetSdk = 34
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            val storeFilePath = System.getenv("STREAMMAX_STORE_FILE")
                ?: keystoreProperties.getProperty("storeFile")
            if (!storeFilePath.isNullOrBlank()) {
                storeFile = file(storeFilePath)
            }
            releaseStoreFile = storeFile
            storePassword = System.getenv("STREAMMAX_STORE_PASSWORD")
                ?: keystoreProperties.getProperty("storePassword")
            keyAlias = System.getenv("STREAMMAX_KEY_ALIAS")
                ?: keystoreProperties.getProperty("keyAlias")
            keyPassword = System.getenv("STREAMMAX_KEY_PASSWORD")
                ?: keystoreProperties.getProperty("keyPassword")
            // minSdk 24: V2 signing is enough; V1 (JAR signing)
            // only adds the Janus risk on Android 7 (finding 55).
            enableV1Signing = false
            enableV2Signing = true
        }
    }

    buildTypes {
        release {
            // Obfuscation: shrink+minify release code.
            isMinifyEnabled = true
            isShrinkResources = true
            val hasReleaseKey = signingConfigs.getByName("release").storeFile?.exists() == true
            if (hasReleaseKey) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
}

flutter {
    source = "../.."
}

// Finding 55: a release build without the release keystore must
// FAIL, never silently fall back to debug signing (a debug-signed
// APK cannot update users' installed app). Checked when a release
// task actually runs, so debug builds are unaffected. The release
// workflow already refuses to run without the keystore secret;
// this guards local release builds the same way.
tasks.configureEach {
    val taskName = name
    if (taskName == "preReleaseBuild" ||
        ((taskName.startsWith("assemble") ||
            taskName.startsWith("bundle") ||
            taskName.startsWith("package")) &&
            taskName.contains("Release"))
    ) {
        doFirst {
            if (releaseStoreFile?.exists() != true) {
                throw GradleException(
                    "Release keystore missing: refusing to build a " +
                        "debug-signed release APK. Put key.properties + " +
                        "the release keystore in place, or build debug."
                )
            }
        }
    }
}

dependencies {
    // Google Cast (Chromecast / Android TV) sender SDK.
    implementation("com.google.android.gms:play-services-cast-framework:22.1.0")
    implementation("androidx.mediarouter:mediarouter:1.7.0")
}
