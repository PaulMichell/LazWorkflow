/* Android application coordinates (c) 2026 Michell Computing.

   Compose Material 3 screens live here. Catalogue 3 codecs were removed.
   This module depends on the empty JVM protocol module, not on Lazarus. */

plugins {
  alias(libs.plugins.android.application)
  alias(libs.plugins.kotlin.compose)
  alias(libs.plugins.ksp)
  alias(libs.plugins.room)
}

room3 {
  schemaDirectory("$projectDir/schemas")
}

android {
  namespace = "computing.michell.monitor"
  compileSdk = libs.versions.compileSdk.get().toInt()

  defaultConfig {
    applicationId = libs.versions.applicationId.get()
    minSdk = libs.versions.minSdk.get().toInt()
    targetSdk = libs.versions.targetSdk.get().toInt()
  }

  compileOptions {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
  }

  buildFeatures {
    compose = true
  }

  testOptions {
    unitTests.isIncludeAndroidResources = true
  }
}

tasks.withType<Test>().configureEach {
  val host = project.findProperty("chaosHost")?.toString()
  if (!host.isNullOrEmpty()) environment("CHAOS_HOST", host)
  val seeds = project.findProperty("chaosSeeds")?.toString()
  if (!seeds.isNullOrEmpty()) environment("CHAOS_SEEDS", seeds)
}

kotlin {
  compilerOptions {
    jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
  }
}

dependencies {
  implementation(project(":protocol"))
  implementation(libs.kotlinx.coroutines.android)
  implementation(libs.security.crypto)
  implementation(platform(libs.compose.bom))
  implementation(libs.compose.ui)
  implementation(libs.compose.material3)
  implementation(libs.compose.ui.tooling.preview)
  debugImplementation(libs.compose.ui.tooling)
  implementation(libs.activity.compose)
  implementation(libs.lifecycle.viewmodel.ktx)
  implementation(libs.lifecycle.viewmodel.compose)
  implementation(libs.okhttp)
  implementation(libs.room.runtime)
  implementation(libs.sqlite.framework)
  ksp(libs.room.compiler)
  testImplementation(libs.junit)
  testImplementation(libs.robolectric)
  testImplementation(libs.asm)
  testImplementation(libs.sqlite.jdbc)
  testImplementation(libs.mockwebserver)
  testImplementation(libs.okhttp.tls)
}
