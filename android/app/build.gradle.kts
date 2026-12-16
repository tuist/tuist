plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.hilt)
    alias(libs.plugins.ksp)
    alias(libs.plugins.kotlin.serialization)
    alias(libs.plugins.play.publisher)
    alias(libs.plugins.openapi.generator)
}

android {
    namespace = "dev.tuist.app"
    compileSdk = 36

    defaultConfig {
        applicationId = "dev.tuist.app"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        // Firebase Cloud Messaging is initialized manually from these values; when any is empty
        // the app skips FCM and push registration is unavailable.
        listOf(
            "FIREBASE_APPLICATION_ID" to "TUIST_ANDROID_FIREBASE_APPLICATION_ID",
            "FIREBASE_PROJECT_ID" to "TUIST_ANDROID_FIREBASE_PROJECT_ID",
            "FIREBASE_API_KEY" to "TUIST_ANDROID_FIREBASE_API_KEY",
            "FIREBASE_GCM_SENDER_ID" to "TUIST_ANDROID_FIREBASE_GCM_SENDER_ID",
        ).forEach { (field, variable) ->
            val value = providers.environmentVariable(variable).getOrElse("")
            buildConfigField("String", field, "\"${value.replace("\\", "\\\\").replace("\"", "\\\"")}\"")
        }
    }

    signingConfigs {
        create("release") {
            val keystorePath = System.getenv("ANDROID_KEYSTORE_PATH")
                ?: file("$rootDir/release.keystore").takeIf { it.exists() }?.absolutePath
            if (keystorePath != null) {
                storeFile = file(keystorePath)
                storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD") ?: ""
                keyAlias = System.getenv("ANDROID_KEY_ALIAS") ?: "tuist"
                keyPassword = System.getenv("ANDROID_KEY_PASSWORD") ?: ""
            }
        }
    }

    buildTypes {
        debug {
            buildConfigField("String", "SERVER_URL", "\"https://tuist.dev\"")
            buildConfigField("String", "OAUTH_CLIENT_ID", "\"b3298a92-3deb-4f5e-a526-b7ad324979b5\"")
        }
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            signingConfig = signingConfigs.getByName("release")
            buildConfigField("String", "SERVER_URL", "\"https://tuist.dev\"")
            buildConfigField("String", "OAUTH_CLIENT_ID", "\"b3298a92-3deb-4f5e-a526-b7ad324979b5\"")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    lint {
        // Glossia updates values-*/strings.xml only after source strings land, so renamed
        // or removed keys stay in translations until its next sync; Android drops them.
        disable += "ExtraTranslation"
    }

    testOptions {
        unitTests {
            isReturnDefaultValues = true
            isIncludeAndroidResources = true
            // The JUnit 4 tests run on the JUnit Platform (Vintage engine), where the Tuist plugin
            // records each test's coverage and leaves out the tests selection skipped.
            all { it.useJUnitPlatform() }
        }
    }

    sourceSets["main"].java.srcDir("${layout.buildDirectory.get()}/generated/openapi/src/main/kotlin")
    sourceSets["androidTest"].assets.srcDir("src/test/resources")
    sourceSets["test"].resources.srcDir("../../app/Fixtures/Navigation")
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

// The Tuist plugin applies JaCoCo when coverage is on. Robolectric defines the app's classes in
// its own class loader without a code source, which JaCoCo skips unless told to include them.
pluginManager.withPlugin("jacoco") {
    tasks.withType<Test>().configureEach {
        extensions.configure<JacocoTaskExtension> {
            isIncludeNoLocationClasses = true
            excludes = listOf("jdk.internal.*")
        }
    }
}

play {
    isolatedSingleProject.set(true)
    val serviceAccountJsonPath = System.getenv("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON")
        ?: file("$rootDir/service-account.json").takeIf { it.exists() }?.absolutePath
    if (serviceAccountJsonPath != null) {
        serviceAccountCredentials.set(file(serviceAccountJsonPath))
    }
    track.set("internal")
    releaseStatus.set(com.github.triplet.gradle.androidpublisher.ReleaseStatus.DRAFT)
    defaultToAppBundles.set(true)
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.activity.compose)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.ui)
    implementation(libs.androidx.ui.graphics)
    implementation(libs.androidx.ui.tooling.preview)
    implementation(libs.androidx.material3)
    debugImplementation(libs.androidx.ui.tooling)

    implementation(libs.androidx.navigation.compose)

    implementation(libs.hilt.android)
    ksp(libs.hilt.compiler)
    implementation(libs.hilt.navigation.compose)

    implementation(libs.retrofit)
    implementation(libs.retrofit.moshi)
    implementation(libs.okhttp)
    implementation(libs.okhttp.logging)
    implementation(libs.moshi)
    implementation(libs.moshi.kotlin)
    ksp(libs.moshi.kotlin.codegen)

    implementation(libs.androidx.security.crypto)
    implementation(libs.androidx.browser)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.kotlinx.coroutines.play.services)
    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.messaging)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.coil.compose)
    implementation(libs.coil.network.okhttp)

    testImplementation(libs.junit)
    testImplementation(libs.mockk)
    testImplementation(libs.turbine)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.okhttp.tls)
    testImplementation(libs.robolectric)
    testRuntimeOnly(libs.junit.vintage.engine)
    testRuntimeOnly(libs.junit.platform.launcher)

    debugImplementation("androidx.compose.ui:ui-test-manifest")
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation("androidx.compose.ui:ui-test-junit4")
    androidTestImplementation("androidx.test.ext:junit:1.2.1")
    androidTestImplementation("androidx.test:runner:1.6.2")
    androidTestImplementation("androidx.test.uiautomator:uiautomator:2.3.0")
    androidTestImplementation(libs.okhttp.mockwebserver)
    androidTestImplementation(libs.okhttp.tls)
}

openApiGenerate {
    generatorName.set("kotlin")
    inputSpec.set("$rootDir/../cli/Sources/TuistServer/OpenAPI/server.yml")
    outputDir.set("${layout.buildDirectory.get()}/generated/openapi")
    apiPackage.set("dev.tuist.app.api")
    modelPackage.set("dev.tuist.app.api.model")
    configOptions.set(mapOf(
        "library" to "jvm-retrofit2",
        "serializationLibrary" to "moshi",
        "useCoroutines" to "true",
        "enumPropertyNaming" to "original",
    ))
    globalProperties.set(mapOf(
        "models" to "",
        "apis" to "",
    ))
    typeMappings.set(mapOf(
        "number" to "Int",
    ))
    importMappings.set(mapOf(
        "Int" to "kotlin.Int",
    ))
}

// With "original" enum naming, an empty-string enum value generates a constant without a name,
// and `name` and `value` entries clash with Kotlin's `Enum.name` and the generated `value`
// property. The plugin ignores `enumNameMappings`, so rename them here; JSON values are unchanged.
// A nested enum puts each entry on its annotation's line, a top-level one on the next line.
tasks.named("openApiGenerate") {
    val generatedSources = layout.buildDirectory.dir("generated/openapi/src/main/kotlin")
    doLast {
        generatedSources.get().asFile.walkTopDown()
            .filter { it.extension == "kt" }
            .forEach { file ->
                val source = file.readText()
                val patched = source
                    .replace(Regex("""(@Json\(name = ""\)\s+)\(""\)"""), "$1EMPTY(\"\")")
                    .replace(Regex("""(@Json\(name = "name"\)\s+)name\("name"\)"""), "$1name_(\"name\")")
                    .replace(Regex("""(@Json\(name = "value"\)\s+)`value`\("value"\)"""), "$1value_(\"value\")")
                if (patched != source) file.writeText(patched)
            }
    }
}

tasks.named("preBuild") {
    dependsOn("openApiGenerate")
}
