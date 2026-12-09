rootProject.name = "tuist-gradle-plugin"

plugins {
    id("dev.tuist") version "0.27.0"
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
