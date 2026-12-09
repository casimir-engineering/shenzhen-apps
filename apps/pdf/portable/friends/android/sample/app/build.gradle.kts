plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Signed with a key of its own, as any other developer's app is: never the key the Friends home apps use. Made at
// the first build (app/sample.jks, not committed).
val sampleKey = file("sample.jks")
if (!sampleKey.exists()) {
    val keytool = File(System.getProperty("java.home"), "bin/keytool").path
    ProcessBuilder(
        keytool, "-genkeypair", "-keystore", sampleKey.path, "-storepass", "friends-sample", "-keypass",
        "friends-sample", "-alias", "sample", "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000",
        "-dname", "CN=Friends Sample",
    ).inheritIO().start().waitFor()
}

android {
    namespace = "com.example.friendssample"
    compileSdk = 36
    defaultConfig {
        applicationId = "com.example.friendssample"
        minSdk = 29
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
    }
    signingConfigs {
        create("sample") {
            storeFile = sampleKey
            storePassword = "friends-sample"
            keyAlias = "sample"
            keyPassword = "friends-sample"
        }
    }
    buildTypes {
        debug { signingConfig = signingConfigs.getByName("sample") }
        release {
            signingConfig = signingConfigs.getByName("sample")
            isMinifyEnabled = true
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
}

kotlin { compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) } }

dependencies {
    // The whole of Friends: the library, its native core and the panel.
    implementation("app.shenzhen:friends-android:" + (providers.gradleProperty("friendsVersion").orNull ?: "26120813"))
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation(platform("androidx.compose:compose-bom:2025.10.01"))
    implementation("androidx.compose.material3:material3")
}
