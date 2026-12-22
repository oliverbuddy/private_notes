import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// 签名配置从 android/key.properties 读取（该文件不入库，本地开发用）；
// CI 上由 GitHub Actions 用 Secrets 解出同一文件（见 .github/workflows/release.yml）。
val keystoreProperties = Properties().apply {
    val f = rootProject.file("key.properties")
    if (f.exists()) {
        load(FileInputStream(f))
    }
}

android {
    namespace = "com.xiaoji.xiaoji"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.xiaoji.xiaoji"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        // 历史拆包产物带 2000 偏移（arm64-v8a ABI_VERSION=2），1.34.0 的
        // versionCode 达到 2135；现已只出 arm64 单包、不再拆包，因此
        // pubspec 的 buildNumber 必须保持在 2136 及以上递增，否则用户
        // 覆盖安装会被 Android 判定为降级。CI 有 versionCode 单调校验。
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        create("release") {
            if (keystoreProperties.isNotEmpty()) {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
            // 显式打开 v1/v2/v3 三重签名：
            // AGP 在 minSdk >= 24 时默认只写 v2（APK 里没有 META-INF/*.SF），
            // 国内常见的「查签名」工具、部分 ROM 安装器只认 v1，会把包误判成
            // 「未签名」；v1 只多几十 KB，换来全链路可识别。v3 供 Android 9+
            // 校验（不影响低版本）。
            enableV1Signing = true
            enableV2Signing = true
            enableV3Signing = true
        }
    }

    packaging {
        jniLibs {
            // release 不带 x86_64 / armeabi-v7a 的 Flutter 引擎，第三方库
            // 残留的 lib/x86_64/libdartjni.so 等一起剔掉，避免 APK 声明
            // 「支持这些 ABI」实际装上去却缺引擎。只出 arm64-v8a 单包。
            excludes += "lib/x86_64/**"
            excludes += "lib/armeabi-v7a/**"
            // 压缩 native 库：AGP 默认把 .so 原样存进 APK（31 MB 的包里约
            // 30 MB 都是 libflutter / libapp / libpdfium / libsqlite3），
            // 改成 deflate 后下载体积大约减半。代价是安装时解压到应用目录，
            // 磁盘占用会比「直接映射 APK 内 .so」更大。
            useLegacyPackaging = true
        }
    }

    buildTypes {
        // 测试包（debug）也用正式签名：装到真机后能直接覆盖正式版，
        // 不会因签名不一致装不上，方便用同一份数据做回归。
        getByName("debug") {
            signingConfig = if (keystoreProperties.isNotEmpty()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
        release {
            // 有签名配置时用正式密钥（本地/CI），否则退回 debug 签名兜底。
            signingConfig = if (keystoreProperties.isNotEmpty()) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            // 注意：Flutter Gradle 插件会在自己的阶段覆盖这里的 abiFilters，
            // 所以「只保留 arm64-v8a」不在这里做，而是由构建命令的
            // `--target-platform android-arm64` 控制
            // （见 .github/workflows/release.yml 与 README）。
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


