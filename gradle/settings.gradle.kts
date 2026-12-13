rootProject.name = "tuist-gradle-plugin"

plugins {
    id("dev.tuist") version "0.29.1"
}

tuist {
    coverage {
        enabled = true
        // Only the plugin's files: a change elsewhere in the monorepo selects no test.
        paths.add("**")
    }
    selectiveTesting {
        strategy = "coverage"
    }
}

buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
