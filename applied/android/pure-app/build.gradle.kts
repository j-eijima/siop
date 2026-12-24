// The pure app (android/app) as a library: its sources, resources and
// manifest, unchanged, so that the app in app/ can add to them. Its tests stay
// in the pure build, which runs them.

plugins {
    id("com.android.library")
    kotlin("android")
    kotlin("plugin.compose")
}

val pureApp = rootDir.resolve("../../android/app/src/main")

android {
    // The pure app's namespace, which its sources import R from.
    namespace = "jp.co.pendako.siop.app"
    compileSdk = 36

    defaultConfig {
        minSdk = 26
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlin {
        jvmToolchain(17)
    }

    buildFeatures {
        compose = true
    }

    sourceSets["main"].apply {
        manifest.srcFile(pureApp.resolve("AndroidManifest.xml"))
        java.setSrcDirs(listOf(pureApp.resolve("kotlin")))
        res.setSrcDirs(listOf(pureApp.resolve("res")))
    }
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.8.1")
    // The same as android/app/build.gradle.kts.
    api(project(":siopkit"))
    implementation(platform("androidx.compose:compose-bom:2025.09.00"))
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.activity:activity-compose:1.10.1")
    implementation("androidx.activity:activity-ktx:1.10.1")
    implementation("androidx.core:core-ktx:1.16.0")
    debugImplementation("androidx.compose.ui:ui-tooling")
}
