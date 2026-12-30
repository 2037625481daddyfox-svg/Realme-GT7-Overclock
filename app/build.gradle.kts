plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}
android {
    namespace = "com.gt7.overclock"
    compileSdk = 35
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    defaultConfig {
        applicationId = "com.gt7.overclock"
        minSdk = 26
        targetSdk = 28
        versionCode = 280000
        versionName = "2.8.000"
    }
}
