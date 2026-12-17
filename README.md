# Career Finder

The Career Finder phone apps read a CV into an editable profile, help find jobs in Saudi Arabia and keep saved openings and application records together. Both support English and Arabic. You can start with an empty profile and enter details by hand.

[Follow a saved job through the code](docs/development.md) to reproduce a two-tab conflict, recover the second draft and check which requests reach a service.

<p>
  <img src="docs/saved-ar.png" width="300" alt="الوظائف المحفوظة بالعربية مع وظيفة تجريبية في الرياض">
  <img src="docs/saved-en.png" width="300" alt="The same fictional iOS opening in the English saved jobs view">
</p>

Try the [web demo](web/README.md#try-a-synthetic-workspace) to save a fictional job and see it in both layouts. No account or employer connection is needed. The [stale tab test](web/README.md#what-if-two-tabs-save-the-same-draft) shows what happens when two tabs try to overwrite the same draft.

## Try it locally

Open the [iPhone app](ios) or [Android app](android) and choose a fictional CV. Check the suggested name, location and job titles before saving. A scanned page can lose text, particularly in tables and columns. The readers preserve manually entered values and leave unsupported facts for you to review.

The native apps start without a live service. CV reading and local editing work independently. Live search, account pairing and application delivery need a configured service. No account or previous job history comes with the source.

## iPhone

Open [CareerFinder.xcodeproj](ios/CareerFinder.xcodeproj) in Xcode, choose the `CareerFinder` scheme and select an iPhone simulator. Use **Product → Test** to build and run the tests. The app targets iOS 16 and later. The test target requires iOS 17 or later. Build with an SDK that includes the iOS 27 App Intents APIs. [project.yml](ios/project.yml) is the XcodeGen specification if you need to regenerate the project.

The [CV reader](ios/Sources/CVProfileReader.swift#L639-L696) checks up to 12 PDF pages. It reads text with PDFKit and uses Vision for scans. On supported devices the app can use on-device language models for suggestions. Voice input needs microphone and speech recognition permission. You can type instead when on-device recognition is unavailable.

The project resolves the pinned Google Mobile Ads and User Messaging Platform packages through Swift Package Manager. The SDKs retain their own terms. Banner requests are off by default. The optional `CAREER_ENABLE_DEMO_ADS` setting accepts `YES` in Debug and recognizes only Google's demo IDs. Release builds keep this integration off.

## Android

Use JDK 17 and Android SDK platform 36. Open [android](android) in Android Studio. The app targets Android 8.0 and later. Keep the iOS source alongside it because a localization test checks the two language catalogs.

From the repository root, run

```sh
cd android
./gradlew :app:testDebugUnitTest
./gradlew :app:assembleDebug
```

Android uses Tesseract4Android and ships with English and Arabic OCR data. The [OCR notices and licenses](android/app/src/main/assets/cv-ocr/notices) identify the upstream revisions and bundled native libraries. This software is based in part on the work of the Independent JPEG Group. The Gradle wrapper includes its [license](android/gradle/wrapper/LICENSE) and [notice](android/gradle/wrapper/NOTICE).

## Connecting a service

The [web app and API](web) have their own local setup. The web service uses [unique indexes](web/drizzle/0000_busy_plazm.sql#L29-L30) to guard against duplicate applications, including when [a network failure leaves delivery uncertain](web/tests/hosted-applications.mjs#L112). The [earlier SQLite companion and pairing tool](companion) is independent of the web app and optional for both native builds.

For a service you administer, replace the reserved `https://career-finder.example` origin consistently in the web configuration, `MobileApplicationPolicy.hostedServiceOrigin` in [Swift](ios/Sources/MobileApplicationClient.swift) and `ServicePages.DEFAULT_ORIGIN` in [Kotlin](android/app/src/main/java/org/example/careerfinder/CareerApi.kt). Use an HTTPS origin without a path, query, credentials or fragment. Selecting a custom pairing address on a phone does not redirect its public search or provider sign-in.

For device signing, use identifiers you control in place of `org.example.careerfinder`. Update the Apple service identifier and background refresh identifier consistently. Account providers need their own configuration. Keep signing material, credentials, private documents and exported workspaces outside the repository.

## What leaves the phone

CV reading takes place on the device. With discovery enabled, importing a CV can start a search automatically and send job titles through the service to Headcount Labs. Search coverage and freshness depend on the source. Review the employer's posting before relying on a result.

Saving to a connected workspace can upload profile details and a CV. An approved application may send the reviewed details and attachment to an employer's provider. A search, saved role or draft does not confirm submission. Check the receipt before retrying an uncertain delivery. Use synthetic records for testing and keep real submission routes disabled.

Job data from [Headcount Labs](https://headcountlabs.com) is attributed under [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/). Job descriptions belong to their employers. Location data credits go to [OpenStreetMap contributors](https://www.openstreetmap.org/copyright) and [Overture Maps](https://overturemaps.org/).
