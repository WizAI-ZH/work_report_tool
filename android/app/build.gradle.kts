plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.work_report_generator"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.example.work_report_generator"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // 优先使用 android/app/debug.keystore（CI 环境从 GitHub Secret 恢复到此路径，
            // 内容与开发者本地 ~/.android/debug.keystore 相同，SHA1 78:71:47:AD...）。
            // 本地开发时此文件不存在则 fallback 到默认 debug 签名（~/.android/debug.keystore），
            // 两者内容一致，故本地和 CI 构建的 APK 签名相同，可覆盖安装/应用内更新。
            val storeFile = file("debug.keystore")
            signingConfig = if (storeFile.exists()) {
                signingConfigs.create("releaseKeystore") {
                    this.storeFile = storeFile
                    storePassword = "android"
                    keyAlias = "androiddebugkey"
                    keyPassword = "android"
                }
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.core:core-ktx:1.13.1")
}
