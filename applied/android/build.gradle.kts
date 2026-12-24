plugins {
    // The same versions as android/build.gradle.kts, which builds the same sources.
    id("com.android.application") version "8.13.2" apply false
    id("com.android.library") version "8.13.2" apply false
    kotlin("jvm") version "2.4.0" apply false
    kotlin("android") version "2.4.0" apply false
    kotlin("plugin.compose") version "2.4.0" apply false
    kotlin("plugin.serialization") version "2.4.0" apply false
}

// siopkit's directory is in the pure build. Its output goes here, so the two
// builds never write over each other.
project(":siopkit") {
    layout.buildDirectory.set(rootProject.layout.buildDirectory.dir("siopkit"))
}
