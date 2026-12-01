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
        // The functional tests run the plugin in separate TestKit daemons, whose coverage the
        // plugin records from the release after 0.24.0 on. Until this build uses that release, a
        // change to the plugin's sources runs every test.
        trackedFiles.addAll(listOf("src/main/**", "src/coverageListener/**"))
    }
}

buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
