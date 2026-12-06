allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// Several Flutter plugins ship Android library modules with an older local
// compileSdk even when the app itself uses API 37. Keep every Android library
// subproject aligned with the app's compile SDK; this does not change targetSdk
// or opt the app into newer runtime behavior.
subprojects {
    plugins.withId("com.android.library") {
        // finalizeDsl runs after each Flutter plugin's build script has set its
        // defaults, but before AGP finalizes the Android DSL. afterEvaluate is
        // too late and AGP rejects changes to compileSdk at that stage.
        extensions.configure<com.android.build.api.variant.AndroidComponentsExtension<com.android.build.api.dsl.LibraryExtension, *, *>>("androidComponents") {
            finalizeDsl { libraryExtension ->
                libraryExtension.compileSdk = 37
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
