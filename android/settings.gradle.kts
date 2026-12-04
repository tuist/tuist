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
    id("dev.tuist") version "0.25.1"
}

tuist {
    coverage {
        enabled = true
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
