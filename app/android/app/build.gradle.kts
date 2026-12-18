import java.util.Base64

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    val networkEnabled = (project.findProperty("dart-defines") as? String)
        ?.split(",")?.any {
            String(Base64.getDecoder().decode(it)) == "TELETINE_NETWORK=true"
        } == true
    if (!networkEnabled) {
        sourceSets.getByName("release").manifest.srcFile("src/offline/AndroidManifest.xml")
    }
    namespace = "com.coilfish.otolith_ring"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.coilfish.otolith_ring"
        minSdk = 26
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // 并存测试：flutter build apk --android-project-arg=appIdSuffix=.v2
        // 会装成独立的应用（独立数据、独立通知图标缓存），名字后面带上后缀。
        val idSuffix = (project.findProperty("appIdSuffix") as? String).orEmpty()
        if (idSuffix.isNotEmpty()) applicationIdSuffix = idSuffix
        manifestPlaceholders["appLabel"] =
            if (idSuffix.isEmpty()) "Teletine" else "Teletine ${idSuffix.trimStart('.')}"
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
            // R8 压缩会删掉 ML Kit（AI Core）初始化要用的类，导致 Generation.getClient() 空指针
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }

    lint {
        checkReleaseBuilds = false
        abortOnError = false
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
    implementation("com.google.mlkit:genai-prompt:1.0.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.10.2")
    // 和蓝牙插件 flutter_reactive_ble 用的是同一个 RxJava 2，只为在 TeletineApp 里装全局错误处理
    implementation("io.reactivex.rxjava2:rxjava:2.2.21")
}
