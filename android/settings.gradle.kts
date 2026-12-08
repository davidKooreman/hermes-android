pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.5.3" apply false
    id("org.jetbrains.kotlin.android") version "2.4.21" apply false
}

include(":app")

// Optional experimental on-device local runtime module: included ONLY when
// ARES_LOCAL_RUNTIME=true so normal remote-only / Play / Automotive / F-Droid
// builds never load Chaquopy, CPython, or native inference artifacts.
if (System.getenv("ARES_LOCAL_RUNTIME") == "true") {
    include(":local-runtime-android")
}


// file_picker 11's AGP >= 9 branch skips the Kotlin plugin, leaving its
// src/main/kotlin sources uncompiled; apply KGP to that module instead.
gradle.projectsLoaded {
    rootProject.allprojects {
        if (name == "file_picker") {
            apply(plugin = "org.jetbrains.kotlin.android")
            afterEvaluate {
                extensions.configure<org.jetbrains.kotlin.gradle.dsl.KotlinAndroidProjectExtension> {
                    compilerOptions {
                        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
                    }
                }
            }
        }
    }
}
