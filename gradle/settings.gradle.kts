rootProject.name = "tuist-gradle-plugin"

plugins {
    id("dev.tuist") version "0.24.0"
}

tuist {
    coverage {
        enabled = true
    }
    selectiveTesting {
        strategy = "coverage"
        // The functional tests run the plugin in a separate TestKit daemon, whose coverage is not
        // recorded yet, so a change to the plugin's sources runs every test.
        trackedFiles.addAll(listOf("src/main/**", "src/coverageListener/**"))
    }
}

buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
