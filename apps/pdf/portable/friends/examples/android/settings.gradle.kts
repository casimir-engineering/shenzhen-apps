// Shows how to add Shenzhen Friends to an Android app, and nothing more: a tiny app that uses Friends only through
// its published library, engineering.casimir:shenzhen-friends (android/README.md). Nothing is copied from the
// Friends sources.
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

@Suppress("UnstableApiUsage")
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
        // Where engineering.casimir:shenzhen-friends comes from: public, no account or token needed.
        // -PfriendsRepo=<folder> builds against a library built locally instead (android/tools/package.sh).
        maven {
            url = uri(
                providers.gradleProperty("friendsRepo").orNull?.let { file(it).toURI().toString() }
                    ?: "https://casimir-engineering.github.io/shenzhen-friends",
            )
        }
    }
}

rootProject.name = "shenzhen-friends-example"
include(":app")
