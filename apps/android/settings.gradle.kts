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
include(":spiti-plugin-kit")
include(":app")
apply(from = "generated-plugins.settings.gradle.kts")
