plugins {
    `kotlin-dsl`
    `java-gradle-plugin`
    `maven-publish`
    id("com.gradle.plugin-publish") version "1.3.1"
    id("com.gradleup.shadow") version "9.0.0-beta12"
}

group = "dev.tuist"
version = findProperty("version")?.takeIf { it != "unspecified" } ?: "0.1.0"

repositories {
    google()
    mavenCentral()
    gradlePluginPortal()
}

dependencies {
    implementation("com.android.tools.build:apksig:8.8.2")
    implementation("com.google.code.gson:gson:2.10.1")
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("com.squareup.retrofit2:retrofit:2.11.0")
    implementation("com.squareup.retrofit2:converter-gson:2.11.0")
    implementation("org.tomlj:tomlj:1.1.1")
    implementation("net.java.dev.jna:jna:5.14.0")
    implementation("org.apache.commons:commons-compress:1.26.1")
    implementation("org.jacoco:org.jacoco.core:0.8.16")

    testImplementation("org.junit.jupiter:junit-jupiter:5.10.2")
    testImplementation("org.junit.jupiter:junit-jupiter-api:5.10.2")
    testRuntimeOnly("org.junit.jupiter:junit-jupiter-engine:5.10.2")
    testImplementation(gradleTestKit())
    testImplementation(kotlin("test"))
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    testImplementation("com.squareup.okhttp3:okhttp-tls:4.12.0")
    // The JaCoCo agent the coverage fixtures run their tests with, without a repository.
    testImplementation("org.jacoco:org.jacoco.agent:0.8.16")
    // The test-retry plugin the quarantine fixtures apply, without a repository.
    testImplementation("org.gradle:test-retry-gradle-plugin:1.6.2")
}

// The JUnit Platform listener that records test-scoped coverage evidence inside test JVMs. It
// runs on the tests' own JVM, which can be Java 8, and is shipped inside the plugin as a jar the
// test tasks load as a Java agent (see `TuistCoverage.kt`).
val coverageListener by sourceSets.creating
dependencies {
    "coverageListenerCompileOnly"("org.junit.platform:junit-platform-launcher:1.10.5")
}
tasks.named<JavaCompile>("compileCoverageListenerJava") {
    options.release.set(8)
    options.compilerArgs.add("-Xlint:-options")
}
val coverageListenerJar = tasks.register<Jar>("coverageListenerJar") {
    from(coverageListener.output)
    archiveFileName.set("tuist-coverage-listener.jar")
    destinationDirectory.set(layout.buildDirectory.dir("coverage-listener"))
    manifest {
        attributes("Premain-Class" to "dev.tuist.gradle.coverage.TuistCoverageAgent")
    }
}

tasks.shadowJar {
    archiveClassifier.set("")
    dependencies {
        exclude(dependency("org.jetbrains.kotlin:.*"))
        exclude(dependency("org.jetbrains:annotations:.*"))
    }
    relocate("okhttp3", "dev.tuist.shadow.okhttp3")
    relocate("retrofit2", "dev.tuist.shadow.retrofit2")
    relocate("okio", "dev.tuist.shadow.okio")
    relocate("com.google.gson", "dev.tuist.shadow.gson")
    relocate("org.tomlj", "dev.tuist.shadow.tomlj")
    relocate("org.antlr", "dev.tuist.shadow.antlr")
    relocate("com.android.apksig", "dev.tuist.shadow.apksig")
    relocate("org.apache.commons.compress", "dev.tuist.shadow.compress")
    relocate("org.apache.commons.io", "dev.tuist.shadow.commons.io")
    relocate("org.apache.commons.lang3", "dev.tuist.shadow.commons.lang3")
    relocate("org.jacoco", "dev.tuist.shadow.jacoco")
    relocate("org.objectweb.asm", "dev.tuist.shadow.asm")
    minimize {
        exclude(dependency("net.java.dev.jna:.*"))
    }
}

tasks.jar {
    archiveClassifier.set("thin")
}

tasks.processResources {
    val pluginVersion = project.version.toString()
    inputs.property("version", pluginVersion)
    filesMatching("dev/tuist/gradle/plugin.properties") {
        expand("version" to pluginVersion)
    }
    from(coverageListenerJar) {
        into("dev/tuist/gradle")
    }
}

listOf(configurations.apiElements, configurations.runtimeElements).forEach { config ->
    config.configure {
        outgoing.artifacts.clear()
        outgoing.artifact(tasks.shadowJar)
    }
}

tasks.test {
    useJUnitPlatform()
    testLogging.exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    maxParallelForks = (Runtime.getRuntime().availableProcessors() / 2).coerceAtLeast(1)
    // Gradle's own daemon arguments, set here rather than in a fixture's gradle.properties, so that
    // with Tuist coverage on the TestKit builds of the tests get its agent appended to them.
    systemProperty("org.gradle.jvmargs", "-Xmx512m -Xms256m -XX:MaxMetaspaceSize=384m -XX:+HeapDumpOnOutOfMemoryError")
}

gradlePlugin {
    website = "https://tuist.dev"
    vcsUrl = "https://github.com/tuist/tuist"
    plugins {
        create("tuist") {
            id = "dev.tuist"
            displayName = "Tuist"
            description = "Integrates Gradle projects with Tuist services including remote build caching and analytics"
            implementationClass = "dev.tuist.gradle.TuistPlugin"
            tags = listOf("build-cache", "remote-cache", "tuist", "analytics")
        }
    }
}

publishing {
    publications {
        create<MavenPublication>("pluginMaven") {
            groupId = "dev.tuist"
            artifactId = "tuist-gradle-plugin"
            version = project.version.toString()
        }
    }
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

tasks.withType<org.jetbrains.kotlin.gradle.tasks.KotlinJvmCompile>().configureEach {
    compilerOptions.jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
}
