pluginManagement {
    repositories { google(); mavenCentral(); gradlePluginPortal() }
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
        exclusiveContent {
            forRepository {
                maven {
                    name = "PinnedAndroidOcr"
                    url = uri("https://jitpack.io")
                    metadataSources {
                        mavenPom()
                        ignoreGradleMetadataRedirection()
                    }
                }
            }
            filter { includeVersion("cz.adaptech.tesseract4android", "tesseract4android", "4.9.0") }
        }
    }
}
rootProject.name = "CareerFinderAndroid"
include(":app")
