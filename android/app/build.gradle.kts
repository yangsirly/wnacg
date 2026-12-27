import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "opensource.wnacg"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    kotlin {
        compilerOptions {
            jvmTarget.set(JvmTarget.JVM_17)
        }
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "opensource.wnacg"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    flavorDimensions += "channel"
    productFlavors {
        create("stable") {
            dimension = "channel"
            applicationId = "opensource.wnacg"
            manifestPlaceholders["appName"] = "wnacg"
        }
        create("beta") {
            dimension = "channel"
            applicationId = "opensource.wnacg.beta"
            manifestPlaceholders["appName"] = "wnacg Beta"
        }
    }

    androidResources {
        localeFilters += listOf("zh", "zh-rCN", "zh-rHK", "zh-rTW", "en")
    }

    packaging {
        resources {
            excludes += setOf(
                "DebugProbesKt.bin",
                "kotlin-tooling-metadata.json",
                "**/*.kotlin_builtins",
                "META-INF/*.kotlin_module",
            )
        }
    }

    testOptions {
        unitTests.isReturnDefaultValues = true
    }

    lint {
        abortOnError = true
    }

    buildTypes {
        release {
            proguardFile("jm-metadata-rules.pro")
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            val splitPerAbi = project.findProperty("split-per-abi")?.toString()?.toBoolean() == true
            val targetPlatformProp = project.findProperty("target-platform")?.toString()
            if (!splitPerAbi && !targetPlatformProp.isNullOrBlank()) {
                val abiMap = mapOf(
                    "android-arm" to "armeabi-v7a",
                    "android-arm64" to "arm64-v8a",
                    "android-x64" to "x86_64",
                )
                val requestedAbis = targetPlatformProp
                    .split(",")
                    .mapNotNull { abiMap[it.trim()] }
                if (requestedAbis.isNotEmpty()) {
                    ndk {
                        abiFilters.clear()
                        abiFilters.addAll(requestedAbis)
                    }
                }
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core:1.13.1")
    // Metadata only: never package desktop/native image decoders, including transitively.
    implementation("io.github.jukomu:jmcomic-api:v1.1.15")
    implementation("io.github.jukomu:jmcomic-core:v1.1.15") {
        exclude(group = "io.github.darkxanter", module = "webp-imageio")
    }
    implementation("io.github.jukomu:jmcomic-android-support:v1.1.15") {
        exclude(group = "io.github.darkxanter", module = "webp-imageio")
    }
    // The SDK must not log response metadata or exception messages.
    runtimeOnly("org.slf4j:slf4j-nop:2.0.12")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs_nio:2.1.4")
    testImplementation("junit:junit:4.13.2")
}
