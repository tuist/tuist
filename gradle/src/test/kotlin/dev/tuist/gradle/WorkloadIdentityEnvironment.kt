package dev.tuist.gradle

/**
 * The variables a CI workload identity is read from. This repository's CI job runs with
 * `id-token: write`, so a TestKit build that inherits the test JVM's environment and expects to
 * have no credential would otherwise exchange the runner's identity.
 */
internal val WORKLOAD_IDENTITY_VARIABLES = setOf(
    "TUIST_OIDC_TOKEN", "TUIST_OIDC_ACCOUNT", "ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN",
    "CIRCLE_OIDC_TOKEN_V2", "CIRCLE_OIDC_TOKEN", "BITRISE_OIDC_ID_TOKEN", "BITRISE_IDENTITY_TOKEN"
)
