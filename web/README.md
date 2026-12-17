# Career Finder on the web

Career Finder is a bilingual React app and TypeScript service for keeping track of jobs, profiles and applications. Open the phone view to try the Arabic and English layouts. The service implements pairing, workspace recovery, document handling and checks on application receipts.

In a configured workspace you can add links manually. In-app employer board browsing stays disabled while source permissions are under review. The code for the service and the phone clients uses example settings. A local build has no access to the hosted service or a real account.

## Local preview

Use Node.js 22.13 or later and npm. From this directory, run

```sh
npm ci
npm run dev
```

Visit [the phone view](http://127.0.0.1:5173/phone). The preview runs on loopback with a simulated sign-in. It shows the interface. The account API still requires an exact trusted HTTPS origin, so a local preview alone cannot pair a phone, save a profile to the service or submit a job application. Use fictional profiles and the [sample PDF](tests/fixtures/readable-resume.pdf). Keep your development database and any local credentials out of Git.

## Try a synthetic workspace

The [browser fixture](tests/fixtures/journey-browser) runs the phone and account views with generated records, a local database and a simulated provider. It uses separate browser storage. From this directory, run

```sh
WORK=$(mktemp -d)
node tests/build-journey-browser.mjs --source-root "$PWD" --output-dir "$WORK/preview"
node tests/serve-journey-browser.mjs --output-dir "$WORK/preview" --state-dir "$WORK/state"
```

Open the loopback address printed by the server in a fresh browser profile. The fixture includes synthetic PDFs. Stop that server with Ctrl+C when you are done.

## What is configured

- A configured service needs a D1 database bound as `DB` and an R2 bucket bound as `BUCKET`. Apply all six numbered [SQL migrations](drizzle) in order to a fresh database before using the API.
- The example origin is `https://career-finder.example`. Account pairing, browser origin checks and the native clients must use the same trusted HTTPS origin. Replace that example consistently only when configuring your own service.
- The Apple identifier is `org.example.careerfinder`. Provider sign-in needs separate credentials. The hosting metadata names the local database and object-store bindings. It contains no production project ID.
- The local preview includes no accounts, saved résumés or employer credentials. It does not grant permission to submit applications. Discovery and submission each have their own checks. Use synthetic records and mocked providers when testing.
- The [server contract](server/README.md) describes the storage and account flows. The [iPhone](../ios) and [Android](../android) source trees are included in this repository.

## Check the source

Keep the [SQLite companion](../companion) beside this directory. Cross-service tests compare URL handling and Unicode validation in both implementations. They use synthetic inputs. See [the toolchain guide](docs/ssr-toolchain.md) for a separate browser PDF check.

```sh
npm run typecheck
npm test
npm run build
npm run test:ssr
```

The production build writes to `dist`. The rendering tests exercise that output locally. The development preview and test suite do not deploy the app.

The included [Noto Sans Arabic](public/fonts/Noto-Sans-Arabic-OFL.txt), [Google Sans](public/brand/Google-Sans-OFL.txt), [UI styles](vendor/shadcn-tailwind-4.13.0.LICENSE.md) and [preview tooling](scripts/vite/sites-vite-plugin.LICENSE) retain their notices. The Google sign-in artwork identifies that sign-in option.
