import java.security.KeyStore
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val publicTestKeyFile = rootProject.file("public-test-key/public-test-key.p12")
val publicTestKeyWord = "public-test-key"

// The private key of the store app, from a file outside the repository
// (docs/COMPANION_STORES.md). Without it, a release build
// gets the public test key, and one for the store is refused below.
val storeKey: Properties? =
    providers.environmentVariable("SEGNO_STORE_KEY").orNull?.let { path ->
        val file = File(path)
        if (!file.isFile) throw GradleException("SEGNO_STORE_KEY names no file: $path")
        val key = Properties().apply { file.inputStream().use { load(it) } }
        for (name in listOf("storeFile", "storePassword", "keyAlias", "keyPassword")) {
            if (key.getProperty(name).isNullOrEmpty()) {
                throw GradleException("The file in SEGNO_STORE_KEY has no $name")
            }
        }
        fun certificate(store: File, password: String, alias: String) =
            KeyStore.getInstance(store, password.toCharArray()).getCertificate(alias)
                ?: throw GradleException("$store has no key called $alias")
        val own = certificate(
            File(key.getProperty("storeFile")),
            key.getProperty("storePassword"),
            key.getProperty("keyAlias"),
        )
        if (own == certificate(publicTestKeyFile, publicTestKeyWord, publicTestKeyWord)) {
            throw GradleException("SEGNO_STORE_KEY is the public test key. Anyone can sign with it.")
        }
        key
    }

// Google Play takes app bundles only, so a release bundle is a build for the
// store.
gradle.taskGraph.whenReady {
    val isForTheStore = allTasks.any { Regex("sign\\w*ReleaseBundle").matches(it.name) }
    if (isForTheStore && storeKey == null) {
        throw GradleException(
            "A build for the store needs the private key. Set SEGNO_STORE_KEY to the file " +
                "that names it (docs/COMPANION_STORES.md).",
        )
    }
}

android {
    namespace = "dev.aquiles.segno.companion"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.aquiles.segno.companion"
        minSdk = flutter.minSdkVersion
        // Not flutter.targetSdkVersion: from 37 on, Android blocks the local
        // network until the app asks for ACCESS_LOCAL_NETWORK, so a Flutter
        // upgrade would cut the app off from the console.
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        // A committed key that proves nothing about who built the app
        // (public-test-key/README.md). A debug key is new on every CI runner,
        // and Android installs an update only over the same key.
        create("publicTestKey") {
            storeFile = publicTestKeyFile
            storePassword = publicTestKeyWord
            keyAlias = publicTestKeyWord
            keyPassword = publicTestKeyWord
        }
        storeKey?.let { key ->
            create("storeKey") {
                storeFile = File(key.getProperty("storeFile"))
                storePassword = key.getProperty("storePassword")
                keyAlias = key.getProperty("keyAlias")
                keyPassword = key.getProperty("keyPassword")
            }
        }
    }

    flavorDimensions += "default"
    productFlavors {
        create("production") {
            dimension = "default"
            manifestPlaceholders["appName"] = "Segno"
        }
        create("development") {
            dimension = "default"
            applicationIdSuffix = ".dev"
            manifestPlaceholders["appName"] = "[DEV] Segno"
        }
    }

    // The lint of a release build reads the plugins as well, and crashes on
    // Java 17 over the camera plugin: it calls List.removeLast(), which came
    // with Java 21.
    lint {
        checkReleaseBuilds = false
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(
                if (storeKey == null) "publicTestKey" else "storeKey",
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
