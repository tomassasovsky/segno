plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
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
            storeFile = rootProject.file("public-test-key/public-test-key.p12")
            storePassword = "public-test-key"
            keyAlias = "public-test-key"
            keyPassword = "public-test-key"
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

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("publicTestKey")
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
