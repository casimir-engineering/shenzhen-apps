plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Signed with a key of its own, as any other developer's app is. Made at the first build (app/example.jks, not
// committed).
val exampleKey = file("example.jks")
if (!exampleKey.exists()) {
    val keytool = File(System.getProperty("java.home"), "bin/keytool").path
    ProcessBuilder(
        keytool, "-genkeypair", "-keystore", exampleKey.path, "-storepass", "friends-example", "-keypass",
        "friends-example", "-alias", "example", "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000",
        "-dname", "CN=Shenzhen Friends example",
    ).inheritIO().start().waitFor()
}

android {
    namespace = "com.example.shenzhenfriends"
    compileSdk = 36
    defaultConfig {
        applicationId = "com.example.shenzhenfriends"
        minSdk = 29
        targetSdk = 35
        versionCode = 1
        versionName = "1.0"
    }
    signingConfigs {
        create("example") {
            storeFile = exampleKey
            storePassword = "friends-example"
            keyAlias = "example"
            keyPassword = "friends-example"
        }
    }
    buildTypes {
        debug { signingConfig = signingConfigs.getByName("example") }
        release {
            signingConfig = signingConfigs.getByName("example")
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
    implementation("engineering.casimir:shenzhen-friends:" + (providers.gradleProperty("friendsVersion").orNull ?: "26120815"))
    implementation("androidx.activity:activity-compose:1.11.0")
    implementation(platform("androidx.compose:compose-bom:2025.10.01"))
    implementation("androidx.compose.material3:material3")
}
