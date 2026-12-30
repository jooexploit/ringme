import java.io.File
import java.io.FileInputStream
import java.net.URI
import java.security.MessageDigest
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: put a key.properties next to this module's parent
// (app/android/key.properties, gitignored) with storeFile/storePassword/
// keyAlias/keyPassword, or set RINGME_KEYSTORE* env vars. Without one,
// release builds fall back to the debug key (sideloading only) — the
// keystore itself must never be committed.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}
fun signingValue(prop: String, env: String): String? =
    keystoreProperties.getProperty(prop) ?: System.getenv(env)

android {
    namespace = "tech.apishoky.ringme_app"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "tech.apishoky.ringme_app"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            val store = signingValue("storeFile", "RINGME_KEYSTORE")
            if (store != null) {
                storeFile = file(store)
                storePassword = signingValue("storePassword", "RINGME_KEYSTORE_PASSWORD")
                keyAlias = signingValue("keyAlias", "RINGME_KEY_ALIAS")
                keyPassword = signingValue("keyPassword", "RINGME_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // Real release key when configured (see above); otherwise
            // debug-signed fallback for direct sideloading.
            signingConfig = if (signingValue("storeFile", "RINGME_KEYSTORE") != null) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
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
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
}

// TinyASR native library (Apache-2.0, https://github.com/dkaraush/tinyasr):
// prebuilt libtinyasr.so per ABI, fetched at build time with pinned
// SHA-256, into src/main/jniLibs (gitignored). Set TINYASR_NATIVE_DIR
// to a folder with <abi>/libtinyasr.so to build it from source instead.
val tinyAsrAbis = listOf("arm64-v8a", "armeabi-v7a", "x86_64")
val tinyAsrSha256 = mapOf(
    "arm64-v8a" to "108b707e6814a2968d0102182cb47051719a92ca651d14ce4d656fed3dc6f676",
    "armeabi-v7a" to "5fe4b37509842dc7e5e1c0accbd91ff58286a754a46fae62895fbefb58b9b5a9",
    "x86_64" to "8bd5a52ed084b20db68f6ae57d4d7d63983204715ada62f95bf67b911885c490",
)
val fetchTinyAsrNative by tasks.registering {
    val jniRoot = layout.projectDirectory.dir("src/main/jniLibs")
    outputs.dir(jniRoot)
    doLast {
        val localDir = System.getenv("TINYASR_NATIVE_DIR")
        for (abi in tinyAsrAbis) {
            val destDir = jniRoot.dir(abi).asFile
            destDir.mkdirs()
            val dest = File(destDir, "libtinyasr.so")
            if (localDir != null) {
                File(localDir, "$abi/libtinyasr.so").copyTo(dest, overwrite = true)
                continue
            }
            if (!dest.exists()) {
                val url = "https://github.com/vahid75hj/tinyasr_flutter/releases/" +
                    "download/v0.1.0/libtinyasr-$abi.so"
                logger.lifecycle("Downloading TinyASR native library: $url")
                URI(url).toURL().openStream().use { input ->
                    dest.outputStream().use { input.copyTo(it) }
                }
            }
            val digest = MessageDigest.getInstance("SHA-256")
                .digest(dest.readBytes())
                .joinToString("") { "%02x".format(it) }
            check(digest == tinyAsrSha256[abi]) {
                "libtinyasr.so ($abi) SHA-256 mismatch: $digest"
            }
        }
    }
}
tasks.named("preBuild") { dependsOn(fetchTinyAsrNative) }
