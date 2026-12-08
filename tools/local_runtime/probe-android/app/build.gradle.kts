plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("com.chaquo.python")
}

val probeMode = (findProperty("probeMode") as String?) ?: "mobile-hermes-314"
val probeBuildPython = findProperty("probeBuildPython") as String?
val repoRoot = rootDir.parentFile.parentFile.parentFile

android {
    namespace = "com.hermesagent.ares.localprobe"
    compileSdk = 36

    defaultConfig {
        applicationId = "com.hermesagent.ares.localprobe"
        minSdk = 24
        targetSdk = 36
        versionCode = 1
        versionName = "0.2.0-mobile-probe"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    sourceSets {
        getByName("main") {
            val probeAssets = repoRoot.resolve("build/local-runtime/probe-assets")
            if (probeMode == "mobile-hermes-314" && probeAssets.isDirectory) {
                assets.srcDirs("src/main/assets", probeAssets.absolutePath)
            }
            val llamaJniLibs = repoRoot.resolve("build/local-runtime/llama-jni")
            if (llamaJniLibs.isDirectory) {
                jniLibs.srcDirs("src/main/jniLibs", llamaJniLibs.absolutePath)
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    packaging {
        jniLibs {
            useLegacyPackaging = false
        }
    }

    androidResources {
        noCompress += listOf("tgz")
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

chaquopy {
    defaultConfig {
        when (probeMode) {
            "hermes-full-314" -> {
                version = "3.14"
                buildPython(probeBuildPython ?: "/opt/homebrew/bin/python3.14")
                pip {
                    install("-r", repoRoot.resolve("build/local-runtime/scratch/hermes-full-android-314.txt").absolutePath)
                }
            }
            "hermes-full-313" -> {
                version = "3.13"
                buildPython(
                    probeBuildPython
                        ?: "${System.getProperty("user.home")}/.local/share/uv/python/cpython-3.13.13-macos-aarch64-none/bin/python3.13"
                )
                pip {
                    install("-r", repoRoot.resolve("build/local-runtime/scratch/hermes-full-android-314.txt").absolutePath)
                }
            }
            "probe-314" -> {
                version = "3.14"
                buildPython(probeBuildPython ?: "/opt/homebrew/bin/python3.14")
                pyc {
                    src = false
                }
                pip {
                    options("--require-hashes")
                    install("-r", repoRoot.resolve("android/local-runtime/requirements-probe-android-314.lock").absolutePath)
                }
            }
            "mobile-hermes-314" -> {
                version = "3.14"
                buildPython(probeBuildPython ?: "/opt/homebrew/bin/python3.14")
                pyc {
                    src = false
                }
                pip {
                    options(
                        "--require-hashes",
                        "--find-links",
                        repoRoot.resolve("build/local-runtime/wheels").absolutePath,
                    )
                    install(
                        "-r",
                        repoRoot.resolve("android/local-runtime/requirements-hermes-mobile-android-314.lock").absolutePath,
                    )
                }
            }
            else -> error("Unsupported probeMode: $probeMode")
        }
    }

    if (probeMode == "probe-314") {
        sourceSets {
            getByName("main") {
                val stagedHermes = repoRoot.resolve("build/local-runtime/hermes-v0.23.6-py")
                if (stagedHermes.isDirectory) {
                    srcDirs("src/main/python", stagedHermes.absolutePath)
                } else {
                    srcDirs("src/main/python")
                }
            }
        }
    } else if (probeMode == "mobile-hermes-314") {
        // Hermes source is extracted onto the REAL Android filesystem from APK assets,
        // NOT embedded inside Chaquopy's zip AssetFinder.
        sourceSets {
            getByName("main") {
                srcDirs("src/main/python")
            }
        }
    }
}

dependencies {
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test:rules:1.6.1")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
}
