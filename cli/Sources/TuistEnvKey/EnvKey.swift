import ArgumentParser
import Foundation
import TuistEnvironment

public enum EnvKey: String, CaseIterable {
    // BUILD

    case buildBinaryCache = "TUIST_BUILD_BINARY_CACHE"

    // BUILD OPTIONS

    case buildOptionsScheme = "TUIST_BUILD_OPTIONS_SCHEME"
    case buildOptionsGenerate = "TUIST_BUILD_OPTIONS_GENERATE"
    case buildOptionsClean = "TUIST_BUILD_OPTIONS_CLEAN"
    case buildOptionsPath = "TUIST_BUILD_OPTIONS_PATH"
    case buildOptionsDevice = "TUIST_BUILD_OPTIONS_DEVICE"
    case buildOptionsPlatform = "TUIST_BUILD_OPTIONS_PLATFORM"
    case buildOptionsOS = "TUIST_BUILD_OPTIONS_OS"
    case buildOptionsRosetta = "TUIST_BUILD_OPTIONS_ROSETTA"
    case buildOptionsConfiguration = "TUIST_BUILD_OPTIONS_CONFIGURATION"
    case buildOptionsOutputPath = "TUIST_BUILD_OPTIONS_BUILD_OUTPUT_PATH"
    case buildOptionsDerivedDataPath = "TUIST_BUILD_OPTIONS_DERIVED_DATA_PATH"
    case buildOptionsGenerateOnly = "TUIST_BUILD_OPTIONS_GENERATE_ONLY"
    case buildOptionsPassthroughXcodeBuildArguments = "TUIST_BUILD_OPTIONS_PASSTHROUGH_XCODE_BUILD_ARGUMENTS"

    // CLEAN

    case cleanCleanCategories = "TUIST_CLEAN_CLEAN_CATEGORIES"
    case cleanPath = "TUIST_CLEAN_PATH"
    case cleanRemote = "TUIST_CLEAN_REMOTE"

    // DUMP

    case dumpPath = "TUIST_DUMP_PATH"
    case dumpManifest = "TUIST_DUMP_MANIFEST"

    // EDIT

    case editPath = "TUIST_EDIT_PATH"
    case editPermanent = "TUIST_EDIT_PERMANENT"
    case editOnlyCurrentDirectory = "TUIST_EDIT_ONLY_CURRENT_DIRECTORY"

    // INSTALL

    case installPath = "TUIST_INSTALL_PATH"
    case installUpdate = "TUIST_INSTALL_UPDATE"
    case installPassthroughArguments = "TUIST_INSTALL_PASSTHROUGH_ARGUMENTS"

    // GENERATE

    case generatePath = "TUIST_GENERATE_PATH"
    case generateOpen = "TUIST_GENERATE_OPEN"
    case generateBinaryCache = "TUIST_GENERATE_BINARY_CACHE"
    case generateCacheProfile = "TUIST_GENERATE_CACHE_PROFILE"

    // GRAPH

    case graphSkipTestTargets = "TUIST_GRAPH_SKIP_TEST_TARGETS"
    case graphSkipExternalDependencies = "TUIST_GRAPH_SKIP_EXTERNAL_DEPENDENCIES"
    case graphPlatform = "TUIST_GRAPH_PLATFORM"
    case graphFormat = "TUIST_GRAPH_FORMAT"
    case graphOpen = "TUIST_GRAPH_OPEN"
    case graphLayoutAlgorithm = "TUIST_GRAPH_LAYOUT_ALGORITHM"
    case graphTargets = "TUIST_GRAPH_TARGETS"
    case graphPath = "TUIST_GRAPH_PATH"
    case graphOutputPath = "TUIST_GRAPH_OUTPUT_PATH"
    case graphSkipMacroSupportTargets = "TUIST_GRAPH_SKIP_MACRO_SUPPORT_TARGETS"

    // INIT

    case initPlatform = "TUIST_INIT_PLATFORM"
    case initName = "TUIST_INIT_NAME"
    case initTemplate = "TUIST_INIT_TEMPLATE"
    case initPath = "TUIST_INIT_PATH"
    case initAnswers = "TUIST_INIT_ANSWERS"

    // MIGRATION

    case migrationSettingsToXcconfigXcodeprojPath = "TUIST_MIGRATION_SETTINGS_TO_XCCONFIG_XCODEPROJ_PATH"
    case migrationSettingsToXcconfigXcconfigPath = "TUIST_MIGRATION_SETTINGS_TO_XCCONFIG_XCCONFIG_PATH"
    case migrationSettingsToXcconfigTarget = "TUIST_MIGRATION_SETTINGS_TO_XCCONFIG_TARGET"
    case migrationCheckEmptySettingsXcodeprojPath = "TUIST_MIGRATION_CHECK_EMPTY_SETTINGS_XCODEPROJ_PATH"
    case migrationCheckEmptySettingsTarget = "TUIST_MIGRATION_CHECK_EMPTY_SETTINGS_TARGET"
    case migrationListTargetsXcodeprojPath = "TUIST_MIGRATION_LIST_TARGETS_XCODEPROJ_PATH"

    // PLUGIN

    case pluginArchivePath = "TUIST_PLUGIN_ARCHIVE_PATH"
    case pluginBuildBuildTests = "TUIST_PLUGIN_BUILD_BUILD_TESTS"
    case pluginBuildShowBinPath = "TUIST_PLUGIN_BUILD_SHOW_BIN_PATH"
    case pluginBuildTargets = "TUIST_PLUGIN_BUILD_TARGETS"
    case pluginBuildProducts = "TUIST_PLUGIN_BUILD_PRODUCTS"
    case pluginRunBuildTests = "TUIST_PLUGIN_RUN_BUILD_TESTS"
    case pluginRunSkipBuild = "TUIST_PLUGIN_RUN_SKIP_BUILD"
    case pluginRunTask = "TUIST_PLUGIN_RUN_TASK"
    case pluginRunArguments = "TUIST_PLUGIN_RUN_ARGUMENTS"
    case pluginTestBuildTests = "TUIST_PLUGIN_TEST_BUILD_TESTS"
    case pluginTestTestProducts = "TUIST_PLUGIN_TEST_TEST_PRODUCTS"

    // PLUGIN OPTIONS

    case pluginOptionsConfiguration = "TUIST_PLUGIN_OPTIONS_CONFIGURATION"
    case pluginOptionsPath = "TUIST_PLUGIN_OPTIONS_PATH"

    // LINT

    case lintImplicitDependenciesPath = "TUIST_LINT_IMPLICIT_DEPENDENCIES_PATH"

    // Redundant

    case lintRedundantDependenciesPath = "TUIST_LINT_REDUNDANT_DEPENDENCIES_PATH"

    // INSPECT DEPENDENCIES

    case inspectDependenciesPath = "TUIST_INSPECT_DEPENDENCIES_PATH"
    case inspectDependenciesOnly = "TUIST_INSPECT_DEPENDENCIES_ONLY"

    // INSPECT BUILD

    case inspectBuildPath = "TUIST_INSPECT_BUILD_PATH"
    case inspectBuildDerivedDataPath = "TUIST_INSPECT_BUILD_DERIVED_DATA_PATH"

    // INSPECT BUNDLE

    case inspectBundle = "TUIST_INSPECT_BUNDLE"
    case inspectBundleJSON = "TUIST_INSPECT_BUNDLE_JSON"
    case inspectBundlePath = "TUIST_INSPECT_BUNDLE_PATH"
    case inspectBundleConfiguration = "TUIST_INSPECT_BUNDLE_CONFIGURATION"
    case inspectBundlePlatform = "TUIST_INSPECT_BUNDLE_PLATFORM"
    case inspectBundleDerivedDataPath = "TUIST_INSPECT_BUNDLE_DERIVED_DATA_PATH"
    case bundleTags = "TUIST_BUNDLE_TAGS"

    // INSPECT TEST

    case inspectTestPath = "TUIST_INSPECT_TEST_PATH"
    case inspectTestDerivedDataPath = "TUIST_INSPECT_TEST_DERIVED_DATA_PATH"
    case inspectTestResultBundlePath = "TUIST_INSPECT_TEST_RESULT_BUNDLE_PATH"
    case inspectTestMode = "TUIST_INSPECT_TEST_MODE"

    // RUN

    case runBuildTests = "TUIST_RUN_BUILD_TESTS"
    case runSkipBuild = "TUIST_RUN_SKIP_BUILD"
    case runTask = "TUIST_RUN_TASK"
    case runArguments = "TUIST_RUN_ARGUMENTS"
    case runGenerate = "TUIST_RUN_GENERATE"
    case runClean = "TUIST_RUN_CLEAN"
    case runPath = "TUIST_RUN_PATH"
    case runConfiguration = "TUIST_RUN_CONFIGURATION"
    case runDevice = "TUIST_RUN_DEVICE"
    case runOS = "TUIST_RUN_OS"
    case runRosetta = "TUIST_RUN_ROSETTA"
    case runScheme = "TUIST_RUN_SCHEME"

    // RUNNER

    case runnerSSHJobRef = "TUIST_RUNNER_SSH_JOB_REF"
    case runnerSSHPath = "TUIST_RUNNER_SSH_PATH"
    case runnerVNCJobRef = "TUIST_RUNNER_VNC_JOB_REF"
    case runnerVNCPath = "TUIST_RUNNER_VNC_PATH"

    // SCAFFOLD

    case scaffoldTemplate = "TUIST_SCAFFOLD_TEMPLATE"
    case scaffoldJson = "TUIST_SCAFFOLD_JSON"
    case scaffoldPath = "TUIST_SCAFFOLD_PATH"
    case scaffoldListJson = "TUIST_SCAFFOLD_LIST_JSON"
    case scaffoldListPath = "TUIST_SCAFFOLD_LIST_PATH"

    // TEST

    case testScheme = "TUIST_TEST_SCHEME"
    case testClean = "TUIST_TEST_CLEAN"
    case testNoUpload = "TUIST_TEST_NO_UPLOAD"
    case testPath = "TUIST_TEST_PATH"
    case testDevice = "TUIST_TEST_DEVICE"
    case testPlatform = "TUIST_TEST_PLATFORM"
    case testOS = "TUIST_TEST_OS"
    case testDestination = "TUIST_TEST_DESTINATION"
    case testRosetta = "TUIST_TEST_ROSETTA"
    case testConfiguration = "TUIST_TEST_CONFIGURATION"
    case testSkipUITests = "TUIST_TEST_SKIP_UITESTS"
    case testSkipUnitTests = "TUIST_TEST_SKIP_UNITTESTS"
    case testResultBundlePath = "TUIST_TEST_RESULT_BUNDLE_PATH"
    case testCoverageOutputPath = "TUIST_TEST_COVERAGE_OUTPUT_PATH"
    case testDerivedDataPath = "TUIST_TEST_DERIVED_DATA_PATH"
    case testRetryCount = "TUIST_TEST_RETRY_COUNT"
    case testTestPlan = "TUIST_TEST_TEST_PLAN"
    case testTestTargets = "TUIST_TEST_TEST_TARGETS"
    case testSkipTestTargets = "TUIST_TEST_SKIP_TEST_TARGETS"
    case testConfigurations = "TUIST_TEST_CONFIGURATIONS"
    case testSkipConfigurations = "TUIST_TEST_SKIP_CONFIGURATIONS"
    case testGenerateOnly = "TUIST_TEST_GENERATE_ONLY"
    case testBinaryCache = "TUIST_TEST_BINARY_CACHE"
    case testSelectiveTesting = "TUIST_TEST_SELECTIVE_TESTING"
    case testWithoutBuilding = "TUIST_TEST_WITHOUT_BUILDING"
    case testBuildOnly = "TUIST_TEST_BUILD_ONLY"
    case testSkipQuarantine = "TUIST_TEST_SKIP_QUARANTINE"
    case testShardMax = "TUIST_TEST_SHARD_MAX"
    case testShardMin = "TUIST_TEST_SHARD_MIN"
    case testShardTotal = "TUIST_TEST_SHARD_TOTAL"
    case testShardMaxDuration = "TUIST_TEST_SHARD_MAX_DURATION"
    case testShardGranularity = "TUIST_TEST_SHARD_GRANULARITY"
    case testShardIndex = "TUIST_SHARD_INDEX"
    case testShardReference = "TUIST_SHARD_REFERENCE"
    case testShardPlanId = "TUIST_SHARD_PLAN_ID"
    case testShardSkipUpload = "TUIST_TEST_SHARD_SKIP_UPLOAD"
    case testShardArchivePath = "TUIST_TEST_SHARD_ARCHIVE_PATH"
    case testStressNewTests = "TUIST_TEST_STRESS_NEW_TESTS"
    case testSnapshots = "TUIST_TEST_SNAPSHOTS"
    case testSnapshotSet = "TUIST_TEST_SNAPSHOT_SET"

    // TEST SHOW

    case testShowId = "TUIST_TEST_SHOW_ID"
    case testShowProject = "TUIST_TEST_SHOW_PROJECT"
    case testShowPath = "TUIST_TEST_SHOW_PATH"
    case testShowJson = "TUIST_TEST_SHOW_JSON"

    // TEST CASE LIST

    case testCaseListPath = "TUIST_TEST_CASE_LIST_PATH"
    case testCaseListProject = "TUIST_TEST_CASE_LIST_PROJECT"
    case testCaseListFlaky = "TUIST_TEST_CASE_LIST_FLAKY"
    case testCaseListQuarantined = "TUIST_TEST_CASE_LIST_QUARANTINED"
    case testCaseListSkipTesting = "TUIST_TEST_CASE_LIST_SKIP_TESTING"
    case testCaseListPage = "TUIST_TEST_CASE_LIST_PAGE"
    case testCaseListPageSize = "TUIST_TEST_CASE_LIST_PAGE_SIZE"
    case testCaseListJson = "TUIST_TEST_CASE_LIST_JSON"

    // TEST CASE SHOW

    case testCaseShowIdentifier = "TUIST_TEST_CASE_SHOW_IDENTIFIER"
    case testCaseShowProject = "TUIST_TEST_CASE_SHOW_PROJECT"
    case testCaseShowPath = "TUIST_TEST_CASE_SHOW_PATH"
    case testCaseShowJson = "TUIST_TEST_CASE_SHOW_JSON"

    // TEST CASE UPDATE

    case testCaseUpdateIdentifier = "TUIST_TEST_CASE_UPDATE_IDENTIFIER"
    case testCaseUpdateState = "TUIST_TEST_CASE_UPDATE_STATE"
    case testCaseUpdateFlaky = "TUIST_TEST_CASE_UPDATE_FLAKY"
    case testCaseUpdateProject = "TUIST_TEST_CASE_UPDATE_PROJECT"
    case testCaseUpdatePath = "TUIST_TEST_CASE_UPDATE_PATH"
    case testCaseUpdateJson = "TUIST_TEST_CASE_UPDATE_JSON"

    // TEST CASE EVENTS

    case testCaseEventsIdentifier = "TUIST_TEST_CASE_EVENTS_IDENTIFIER"
    case testCaseEventsProject = "TUIST_TEST_CASE_EVENTS_PROJECT"
    case testCaseEventsPath = "TUIST_TEST_CASE_EVENTS_PATH"
    case testCaseEventsJson = "TUIST_TEST_CASE_EVENTS_JSON"
    case testCaseEventsPage = "TUIST_TEST_CASE_EVENTS_PAGE"
    case testCaseEventsPageSize = "TUIST_TEST_CASE_EVENTS_PAGE_SIZE"

    // TEST CASE RUN LIST

    case testCaseRunListIdentifier = "TUIST_TEST_CASE_RUN_LIST_IDENTIFIER"
    case testCaseRunListProject = "TUIST_TEST_CASE_RUN_LIST_PROJECT"
    case testCaseRunListPath = "TUIST_TEST_CASE_RUN_LIST_PATH"
    case testCaseRunListFlaky = "TUIST_TEST_CASE_RUN_LIST_FLAKY"
    case testCaseRunListTestRunId = "TUIST_TEST_CASE_RUN_LIST_TEST_RUN_ID"
    case testCaseRunListPage = "TUIST_TEST_CASE_RUN_LIST_PAGE"
    case testCaseRunListPageSize = "TUIST_TEST_CASE_RUN_LIST_PAGE_SIZE"
    case testCaseRunListJson = "TUIST_TEST_CASE_RUN_LIST_JSON"

    // TEST CASE RUN SHOW

    case testCaseRunShowId = "TUIST_TEST_CASE_RUN_SHOW_ID"
    case testCaseRunShowProject = "TUIST_TEST_CASE_RUN_SHOW_PROJECT"
    case testCaseRunShowPath = "TUIST_TEST_CASE_RUN_SHOW_PATH"
    case testCaseRunShowJson = "TUIST_TEST_CASE_RUN_SHOW_JSON"

    // ORGANIZATION BILLING

    case organizationBillingOrganizationName = "TUIST_ORGANIZATION_BILLING_ORGANIZATION_NAME"
    case organizationBillingPath = "TUIST_ORGANIZATION_BILLING_PATH"

    // ORGANIZATION CREATE

    case organizationCreateOrganizationName = "TUIST_ORGANIZATION_CREATE_ORGANIZATION_NAME"
    case organizationCreatePath = "TUIST_ORGANIZATION_CREATE_PATH"

    // ORGANIZATION DELETE

    case organizationDeleteOrganizationName = "TUIST_ORGANIZATION_DELETE_ORGANIZATION_NAME"
    case organizationDeletePath = "TUIST_ORGANIZATION_DELETE_PATH"

    // PROJECT TOKEN

    case projectTokenFullHandle = "TUIST_PROJECT_TOKEN_FULL_HANDLE"
    case projectTokenPath = "TUIST_PROJECT_TOKEN_PATH"
    case projectTokenId = "TUIST_PROJECT_TOKEN_ID"

    // ACCOUNT TOKENS

    case accountTokensAccountHandle = "TUIST_ACCOUNT_TOKENS_ACCOUNT_HANDLE"
    case accountTokensPath = "TUIST_ACCOUNT_TOKENS_PATH"
    case accountTokensName = "TUIST_ACCOUNT_TOKENS_NAME"
    case accountTokensScopes = "TUIST_ACCOUNT_TOKENS_SCOPES"
    case accountTokensExpires = "TUIST_ACCOUNT_TOKENS_EXPIRES"
    case accountTokensProjects = "TUIST_ACCOUNT_TOKENS_PROJECTS"

    // ORGANIZATION LIST

    case organizationListJson = "TUIST_ORGANIZATION_LIST_JSON"
    case organizationListPath = "TUIST_ORGANIZATION_LIST_PATH"

    // ORGANIZATION REMOVE INVITE

    case organizationRemoveInviteOrganizationName = "TUIST_ORGANIZATION_REMOVE_INVITE_ORGANIZATION_NAME"
    case organizationRemoveInviteEmail = "TUIST_ORGANIZATION_REMOVE_INVITE_EMAIL"
    case organizationRemoveInvitePath = "TUIST_ORGANIZATION_REMOVE_INVITE_PATH"

    // ORGANIZATION REMOVE MEMBER

    case organizationRemoveMemberOrganizationName = "TUIST_ORGANIZATION_REMOVE_MEMBER_ORGANIZATION_NAME"
    case organizationRemoveMemberUsername = "TUIST_ORGANIZATION_REMOVE_MEMBER_USERNAME"
    case organizationRemoveMemberPath = "TUIST_ORGANIZATION_REMOVE_MEMBER_PATH"

    // ORGANIZATION REMOVE SSO

    case organizationRemoveSSOOrganizationName = "TUIST_ORGANIZATION_REMOVE_SSO_ORGANIZATION_NAME"
    case organizationRemoveSSOPath = "TUIST_ORGANIZATION_REMOVE_SSO_PATH"

    // ORGANIZATION UPDATE SSO

    case organizationUpdateSSOOrganizationName = "TUIST_ORGANIZATION_UPDATE_SSO_ORGANIZATION_NAME"
    case organizationUpdateSSOProvider = "TUIST_ORGANIZATION_UPDATE_SSO_PROVIDER"
    case organizationUpdateSSOOrganizationId = "TUIST_ORGANIZATION_UPDATE_SSO_ORGANIZATION_ID"
    case organizationUpdateSSOEnrollmentPolicy = "TUIST_ORGANIZATION_UPDATE_SSO_ENROLLMENT_POLICY"
    case organizationUpdateSSOPath = "TUIST_ORGANIZATION_UPDATE_SSO_PATH"

    // PROJECT DELETE

    case projectDeleteFullHandle = "TUIST_PROJECT_DELETE_FULL_HANDLE"
    case projectDeletePath = "TUIST_PROJECT_DELETE_PATH"

    // PROJECT CREATE

    case projectCreateFullHandle = "TUIST_PROJECT_CREATE_FULL_HANDLE"
    case projectCreatePath = "TUIST_PROJECT_CREATE_PATH"
    case projectCreateBuildSystem = "TUIST_PROJECT_CREATE_BUILD_SYSTEM"

    // PROJECT SHOW

    case projectShowFullHandle = "TUIST_PROJECT_SHOW_FULL_HANDLE"
    case projectShowPath = "TUIST_PROJECT_SHOW_PATH"
    case projectShowWeb = "TUIST_PROJECT_SHOW_WEB"

    // ORGANIZATION INVITE

    case organizationInviteOrganizationName = "TUIST_ORGANIZATION_INVITE_ORGANIZATION_NAME"
    case organizationInviteEmail = "TUIST_ORGANIZATION_INVITE_EMAIL"
    case organizationInviteRole = "TUIST_ORGANIZATION_INVITE_ROLE"
    case organizationInvitePath = "TUIST_ORGANIZATION_INVITE_PATH"

    // ORGANIZATION SHOW

    case organizationShowOrganizationName = "TUIST_ORGANIZATION_SHOW_ORGANIZATION_NAME"
    case organizationShowJson = "TUIST_ORGANIZATION_SHOW_JSON"
    case organizationShowPath = "TUIST_ORGANIZATION_SHOW_PATH"

    // PROJECT LIST

    case projectListJson = "TUIST_PROJECT_LIST_JSON"
    case projectListPath = "TUIST_PROJECT_LIST_PATH"

    // BUNDLE LIST

    case bundleListFullHandle = "TUIST_BUNDLE_LIST_FULL_HANDLE"
    case bundleListPath = "TUIST_BUNDLE_LIST_PATH"
    case bundleListGitBranch = "TUIST_BUNDLE_LIST_GIT_BRANCH"
    case bundleListJson = "TUIST_BUNDLE_LIST_JSON"

    // BUNDLE SHOW

    case bundleShowFullHandle = "TUIST_BUNDLE_SHOW_FULL_HANDLE"
    case bundleShowId = "TUIST_BUNDLE_SHOW_ID"
    case bundleShowPath = "TUIST_BUNDLE_SHOW_PATH"
    case bundleShowJson = "TUIST_BUNDLE_SHOW_JSON"

    // BUILD LIST

    case buildListFullHandle = "TUIST_BUILD_LIST_FULL_HANDLE"
    case buildListPath = "TUIST_BUILD_LIST_PATH"
    case buildListGitBranch = "TUIST_BUILD_LIST_GIT_BRANCH"
    case buildListStatus = "TUIST_BUILD_LIST_STATUS"
    case buildListScheme = "TUIST_BUILD_LIST_SCHEME"
    case buildListConfiguration = "TUIST_BUILD_LIST_CONFIGURATION"
    case buildListPage = "TUIST_BUILD_LIST_PAGE"
    case buildListPageSize = "TUIST_BUILD_LIST_PAGE_SIZE"
    case buildListJson = "TUIST_BUILD_LIST_JSON"

    // BUILD SHOW

    case buildShowFullHandle = "TUIST_BUILD_SHOW_FULL_HANDLE"
    case buildShowId = "TUIST_BUILD_SHOW_ID"
    case buildShowPath = "TUIST_BUILD_SHOW_PATH"
    case buildShowJson = "TUIST_BUILD_SHOW_JSON"
    // GENERATION LIST

    case generationListFullHandle = "TUIST_GENERATION_LIST_FULL_HANDLE"
    case generationListPath = "TUIST_GENERATION_LIST_PATH"
    case generationListGitBranch = "TUIST_GENERATION_LIST_GIT_BRANCH"
    case generationListJson = "TUIST_GENERATION_LIST_JSON"

    // GENERATION SHOW

    case generationShowFullHandle = "TUIST_GENERATION_SHOW_FULL_HANDLE"
    case generationShowId = "TUIST_GENERATION_SHOW_ID"
    case generationShowPath = "TUIST_GENERATION_SHOW_PATH"
    case generationShowJson = "TUIST_GENERATION_SHOW_JSON"

    // CACHE RUN LIST

    case cacheRunListFullHandle = "TUIST_CACHE_RUN_LIST_FULL_HANDLE"
    case cacheRunListPath = "TUIST_CACHE_RUN_LIST_PATH"
    case cacheRunListGitBranch = "TUIST_CACHE_RUN_LIST_GIT_BRANCH"
    case cacheRunListJson = "TUIST_CACHE_RUN_LIST_JSON"

    // CACHE RUN SHOW

    case cacheRunShowFullHandle = "TUIST_CACHE_RUN_SHOW_FULL_HANDLE"
    case cacheRunShowId = "TUIST_CACHE_RUN_SHOW_ID"
    case cacheRunShowPath = "TUIST_CACHE_RUN_SHOW_PATH"
    case cacheRunShowJson = "TUIST_CACHE_RUN_SHOW_JSON"

    // COVERAGE COMPLETE
    case coverageCompletePath = "TUIST_COVERAGE_COMPLETE_PATH"
    case coverageCompleteFullHandle = "TUIST_COVERAGE_COMPLETE_FULL_HANDLE"
    case coverageCompleteCommit = "TUIST_COVERAGE_COMPLETE_COMMIT"
    case coverageCompleteJSON = "TUIST_COVERAGE_COMPLETE_JSON"

    // SNAPSHOTS UPLOAD

    case snapshotsUploadPath = "TUIST_SNAPSHOTS_UPLOAD_PATH"
    case snapshotsUploadSet = "TUIST_SNAPSHOTS_UPLOAD_SET"
    case snapshotsUploadFullHandle = "TUIST_SNAPSHOTS_UPLOAD_FULL_HANDLE"
    case snapshotsUploadDiffThreshold = "TUIST_SNAPSHOTS_UPLOAD_DIFF_THRESHOLD"
    case snapshotsUploadSelective = "TUIST_SNAPSHOTS_UPLOAD_SELECTIVE"
    case snapshotsUploadAllImageNamesFile = "TUIST_SNAPSHOTS_UPLOAD_ALL_IMAGE_NAMES_FILE"
    case snapshotsUploadFailOnChanges = "TUIST_SNAPSHOTS_UPLOAD_FAIL_ON_CHANGES"
    case snapshotsUploadJSON = "TUIST_SNAPSHOTS_UPLOAD_JSON"

    // SNAPSHOTS DOWNLOAD

    case snapshotsDownloadPath = "TUIST_SNAPSHOTS_DOWNLOAD_PATH"
    case snapshotsDownloadSet = "TUIST_SNAPSHOTS_DOWNLOAD_SET"
    case snapshotsDownloadFullHandle = "TUIST_SNAPSHOTS_DOWNLOAD_FULL_HANDLE"
    case snapshotsDownloadJSON = "TUIST_SNAPSHOTS_DOWNLOAD_JSON"

    // ORGANIZATION UPDATE MEMBER

    case organizationUpdateMemberOrganizationName = "TUIST_ORGANIZATION_UPDATE_MEMBER_ORGANIZATION_NAME"
    case organizationUpdateMemberUsername = "TUIST_ORGANIZATION_UPDATE_MEMBER_USERNAME"
    case organizationUpdateMemberRole = "TUIST_ORGANIZATION_UPDATE_MEMBER_ROLE"
    case organizationUpdateMemberPath = "TUIST_ORGANIZATION_UPDATE_MEMBER_PATH"

    // REGISTRY LOGIN

    case registryLoginPath = "TUIST_REGISTRY_LOGIN_PATH"

    // REGISTRY LOGOUT

    case registryLogoutPath = "TUIST_REGISTRY_LOGOUT_PATH"

    // REGISTRY SETUP

    case registrySetUpPath = "TUIST_REGISTRY_SETUP_PATH"

    // SETUP CACHE

    case setupCacheKeepRunning = "TUIST_SETUP_CACHE_KEEP_RUNNING"

    // AUTH

    case authPath = "TUIST_AUTH_PATH"
    case authEmail = "TUIST_AUTH_EMAIL"
    case authPassword = "TUIST_AUTH_PASSWORD"

    // SESSION

    case whoamiPath = "TUIST_WHOAMI_PATH"

    // LOGOUT

    case logoutPath = "TUIST_LOGOUT_PATH"

    // AUTH REFRESH-TOKEN

    case authRefreshTokenServerURL = "TUIST_AUTH_REFRESH_TOKEN_SERVER_URL"

    // ANALYTICS

    case analyticsPath = "TUIST_ANALYTICS_PATH"

    // SHARE

    case shareApp = "TUIST_SHARE_APP"
    case shareConfiguration = "TUIST_SHARE_CONFIGURATION"
    case sharePlatform = "TUIST_SHARE_PLATFORM"
    case shareJSON = "TUIST_SHARE_JSON"
    case shareDerivedDataPath = "TUIST_SHARE_DERIVED_DATA_PATH"
    case shareTrack = "TUIST_SHARE_TRACK"
    case shareReleaseNotes = "TUIST_SHARE_RELEASE_NOTES"

    // CACHE

    case cacheExternalOnly = "TUIST_CACHE_EXTERNAL_ONLY"
    case cacheProfile = "TUIST_CACHE_PROFILE"
    case cacheGenerateOnly = "TUIST_CACHE_GENERATE_ONLY"
    case cacheNoUpload = "TUIST_CACHE_NO_UPLOAD"
    case cachePrintHashes = "TUIST_CACHE_PRINT_HASHES"
    case cacheConfiguration = "TUIST_CACHE_CONFIGURATION"
    case cachePath = "TUIST_CACHE_PATH"
    case cacheWarmScratchDirectory = "TUIST_CACHE_WARM_SCRATCH_DIRECTORY"
    case cacheTargets = "TUIST_CACHE_TARGETS"

    // HASH CACHE

    case hashCachePath = "TUIST_HASH_CACHE_PATH"
    case hashCacheConfiguration = "TUIST_HASH_CACHE_CONFIGURATION"

    // HASH TEST

    case hashTestPath = "TUIST_HASH_TEST_PATH"
    case hashTestConfiguration = "TUIST_HASH_TEST_CONFIGURATION"

    // CACHE CONFIG

    case cacheConfigJson = "TUIST_CACHE_CONFIG_JSON"
    case cacheConfigPath = "TUIST_CACHE_CONFIG_PATH"
    case cacheConfigForceRefresh = "TUIST_CACHE_CONFIG_FORCE_REFRESH"
    case cacheConfigServerURL = "TUIST_CACHE_CONFIG_SERVER_URL"

    // BAZEL

    case bazelSetupPath = "TUIST_BAZEL_SETUP_PATH"
    case bazelCredentialHelperPath = "TUIST_BAZEL_CREDENTIAL_HELPER_PATH"

    // RUN REPORT
    // Shared by every command that can write a run report, so it's not prefixed with a
    // command name like the options above. Unrelated to the `tuist run` options.

    case runReportPath = "TUIST_RUN_REPORT_PATH"

    public var envValueString: String? {
        Environment.current.tuistVariables[rawValue]
    }

    public func envValue<T: ExpressibleByArgument>() -> T? {
        guard let envValueString else {
            return nil
        }
        // ArgumentParser reads only `true` and `false`; the other clients (and our docs) also take `1`/`0`
        // and `yes`/`no`, as in `TUIST_TEST_SELECTIVE_TESTING=0`, which would otherwise be ignored.
        if T.self == Bool.self {
            switch envValueString.lowercased() {
            case "1", "true", "yes": return true as? T
            case "0", "false", "no": return false as? T
            default: return nil
            }
        }
        return T(argument: envValueString)
    }

    public func envValue<T: ExpressibleByArgument>() -> [T]? {
        return envValueString?.split(separator: ",").compactMap { T(argument: String($0)) }
    }
}
