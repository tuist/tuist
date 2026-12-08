pluginManagement {
    repositories {
        google {
            content {
                includeGroupByRegex("com\\.android.*")
                includeGroupByRegex("com\\.google.*")
                includeGroupByRegex("androidx.*")
            }
        }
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

rootProject.name = "Tuist"

plugins {
    id("dev.tuist") version "0.26.0"
}

tuist {
    coverage {
        enabled = true
        // The app's files and what its tests read from the rest of the monorepo; a change
        // elsewhere selects no test. The tracked files below outside `android/` must be here too.
        paths.addAll(
            listOf(
                "**",
                "../app/Fixtures/Navigation/**",
                "../cli/Sources/TuistServer/OpenAPI/server.yml",
            )
        )
    }
    selectiveTesting {
        strategy = "coverage"
        // Inputs the unit tests read without them showing in coverage: Android resources and the
        // manifest (Robolectric), test fixtures, and the spec the API models are generated from.
        trackedFiles.addAll(
            listOf(
                "app/src/main/res/**",
                "app/src/main/AndroidManifest.xml",
                "app/src/test/resources/**",
                "../app/Fixtures/Navigation/**",
                "../cli/Sources/TuistServer/OpenAPI/server.yml",
            )
        )
    }
}

buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}

include(":app")
