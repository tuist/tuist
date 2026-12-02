rootProject.name = "tuist-gradle-plugin"

plugins {
    id("dev.tuist") version "0.25.1"
}

tuist {
    coverage {
        enabled = true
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
