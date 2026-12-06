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
        // Flutter plugin build scripts may assign their own compileSdk after
        // the Android library plugin is applied. Apply the alignment after
        // each subproject's build script has finished so AAR metadata checks
        // (for example package_info_plus / jni in sentry_flutter) see API 37.
        afterEvaluate {
            extensions.configure<com.android.build.api.dsl.LibraryExtension>("android") {
                compileSdk = 37
            }
        }
    }
}

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
