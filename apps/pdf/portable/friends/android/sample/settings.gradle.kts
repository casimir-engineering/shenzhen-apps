// A tiny app from "another developer" that uses Shenzhen Friends only through its published package,
// app.shenzhen:friends-android (README.md beside this folder's parent). Nothing is copied from the Friends sources.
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
        // Where app.shenzhen:friends-android comes from. In your app this is the published repository
        // (https://casimir-engineering.github.io/maven); here, by default, the folder tools/package.sh writes.
        maven {
            url = uri(
                providers.gradleProperty("friendsRepo").orNull
                    ?: file("../../../build/friends/android/maven").toURI().toString(),
            )
        }
    }
}

rootProject.name = "friends-sample"
include(":app")
