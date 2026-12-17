# Career Finder on the web

Career Finder is a bilingual React app and TypeScript service for keeping track of jobs, profiles and applications. Open the phone view to try the Arabic and English layouts. The service implements pairing, workspace recovery, document handling and checks on application receipts.

You can save job links in the browser as a guest. In-app employer board browsing stays disabled while source permissions are under review. The service and phone clients use example settings. A local build has no access to the hosted service or a real account.

[Trace a save](../docs/development.md) from the form to IndexedDB and check duplicate links, conflicts and recovery with two fictional jobs.

## Try a synthetic workspace

The [browser demo](tests/fixtures/journey-browser) uses generated records, separate browser storage, a local database and a simulated provider. The phone view keeps employer-board search disabled. Start in the repository root with Node.js 22.13 or later and npm.

```sh
cd web
npm ci
WORK=$(mktemp -d)
node tests/build-journey-browser.mjs --source-root "$PWD" --output-dir "$WORK/preview"
node tests/serve-journey-browser.mjs --output-dir "$WORK/preview" --state-dir "$WORK/state"
```

1. Open the server's printed `origin` in a fresh browser profile. Choose **Add job link**.
2. Enter `https://example.com/jobs/ios`, `iOS Engineer`, `Example Studio` and `Riyadh`. Choose **Save on this phone**.
3. Reload the page, open **Saved** and switch to **العربية**. The same job should appear under **الوظائف المحفوظة**.

The fixture includes synthetic PDFs. Stop the server with Ctrl+C when you are done. For a fresh run from `web`, start again at `WORK=$(mktemp -d)`. This avoids reusing a state directory that may still have a lock.

## What if two tabs save the same draft?

From `web` after `npm ci`, check the vault and the editor without starting a server.

```sh
node tests/phone-vault.mjs
node tests/phone-recovery-isolation.mjs
```

The [test](tests/phone-vault.mjs#L237-L260) uses two clients with shared in-memory storage and real WebCrypto. After the first save, the stale client gets `changed_elsewhere` until it reloads the draft. The [vault](app/phone/vault.ts#L398-L433) checks the revision before encryption and again at commit.

To try this with IndexedDB, open the same demo address in two tabs of one browser profile. In both tabs choose **Add job link** and fill in the title and employer. Use a different, previously unsaved job URL in each tab. Finish both forms before saving either one. Save in the first tab, then the second. The second tab should show **This draft changed in another tab** and keep your edits on screen.

In the second tab, choose **Check saved data and keep edits** inside the dialog. Check the fields and save again. Reload **Saved** to see both jobs. The [editor tests](tests/phone-recovery-isolation.mjs) cover this recovery path.

For a profile or application record, edits to separate fields survive the check. If both tabs changed the same field, compare the values and choose **Use saved value** or **Keep my edit** before saving. A recovered profile has no original field history, so review each difference. If a record was deleted elsewhere, export or discard its unfinished edits. Reopen the job to start a new record.

This flow needs a browser that can store a nonextractable encryption key in IndexedDB. If the browser refuses, keep the editor open and use **Export unfinished job link** to keep a readable copy. Treat the file as private.

## Local preview

For interface work, run `npm run dev` from `web` after `npm ci`.

Visit [the phone view](http://127.0.0.1:5173/phone). The preview runs on loopback with a simulated sign-in. It shows the interface. The account API still requires an exact trusted HTTPS origin, so a local preview alone cannot pair a phone, save a profile to the service or submit a job application. Use fictional profiles and the [sample PDF](tests/fixtures/readable-resume.pdf). Keep your development database and any local credentials out of Git.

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

The compiled browser app, PDF worker and stylesheet point to `/third-party-notices.txt`. The build collects the license files for bundled packages, adds [source credits](vendor/embedded-notices.txt) and lists the two font notices. The server Worker carries its own notices in `dist/server/index.js`. Review those credits when updating dependencies.

The included [Noto Sans Arabic](public/fonts/Noto-Sans-Arabic-OFL.txt), [Google Sans](public/brand/Google-Sans-OFL.txt), [UI styles](vendor/shadcn-tailwind-4.13.0.LICENSE.md) and [preview tooling](scripts/vite/sites-vite-plugin.LICENSE) retain their notices. The Google sign-in artwork identifies that sign-in option.
