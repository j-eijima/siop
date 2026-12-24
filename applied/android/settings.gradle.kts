// The applied Android app: the pure app in android/, with Key Attestation
// added (docs/decisions/0018). It reuses the pure sources where they are
// rather than copying them, and builds them here, so the pure build is
// untouched by it.

pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("org.gradle.toolchains.foojay-resolver-convention") version "1.0.0"
}

dependencyResolutionManagement {
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "siop-applied-android"

/** The pure example's Android build. */
val pure = file("../../android")

// The pure siopkit, as it is: its own build script, its own sources.
include(":siopkit")
project(":siopkit").projectDir = pure.resolve("siopkit")

// The pure app's sources and resources, built as a library so that an app
// here can add to them. See pure-app/build.gradle.kts.
include(":pure-app")

include(":app")
