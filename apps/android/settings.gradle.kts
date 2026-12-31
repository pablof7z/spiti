pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "SpitiAndroid"
include(":core-peer")
include(":core-domain")
include(":spiti-extension-points")
include(":plugin-mosaico")
project(":plugin-mosaico").projectDir = file("../../plugins/mosaico/android")
include(":plugin-pad")
project(":plugin-pad").projectDir = file("../../plugins/pad/android")
include(":app")
