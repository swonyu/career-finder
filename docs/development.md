# What happens when you save a job?

Open two tabs and save a different job in each. The second save can fail even if the URLs have nothing in common. Both tabs opened the same browser draft, and each save replaces the whole draft. The second tab needs the first tab’s changes before it can safely add its own.

## Check the save without a browser

Start at the repository root with Node.js 22.13 or newer and npm. Keep the [companion](../companion/README.md) beside `web` for the cross-service tests. You can leave it stopped.

```sh
cd web
npm ci
node tests/phone-vault.mjs
node tests/phone-recovery-isolation.mjs
```

The install may need network access. Both tests run offline once dependencies are installed. They use fictional records.

- [The vault test](../web/tests/phone-vault.mjs#L237-L260) shares one in-memory store between two clients and uses Node’s WebCrypto. Look for `"ok": true` and `35` groups in its JSON. One case pauses a save after encryption. The faster tab saves first. When the slower one resumes, the store still records just one write.
- [The editor test](../web/tests/phone-recovery-isolation.mjs) runs handlers from `PhoneApp.tsx` with simulated browser and storage calls. Look for `a failed or duplicate job save retains every entered field and its recovery copy` and zero failures.

## Repeat the conflict in IndexedDB

Keep the same shell in `web`. Start the [synthetic workspace](../web/README.md#try-a-synthetic-workspace) at the `WORK=$(mktemp -d)` line. The server prints its loopback `origin`. Use that exact address in two tabs of one fresh browser profile. Leave **Page account** on **Blank guest** in both.

1. Choose **Add job link** in each tab. Fill both forms before saving either. Use **Example Studio** and **Riyadh** for both. In the first tab enter **iOS Engineer** and `https://example.com/jobs/ios`. In the second enter **Android Engineer** and `https://example.com/jobs/android`.
2. Choose **Save on this phone** in the first tab. Wait for the dialog to close, then save in the second tab. Look for **This draft changed in another tab**. Check that **Android Engineer** is still there.
3. In that dialog choose **Check saved data and keep edits**, review the fields and save again. Reload the second tab and open **Saved**. Both jobs should appear. Switch to **العربية** and check that both titles remain under **الوظائف المحفوظة**.
4. Try adding the first job again with `https://example.com/jobs/ios?utm_source=demo`. Expect the duplicate warning. [Job identity](../web/app/phone/model.ts#L54-L65) ignores tracking parameters. Changing only those parameters won’t give you a second job.

Stop the fixture with Ctrl+C. A new port creates a different browser storage origin. The [fixture guide](../web/tests/fixtures/journey-browser/README.md#run) covers restarting with the same port and state directory.

## Trace the write

1. [The editor](../web/app/phone/PhoneApp.tsx#L842-L873) checks the public HTTPS link, title, employer and duplicate key. [`persist`](../web/app/phone/PhoneApp.tsx#L450-L459) validates the snapshot and checks that the workspace still matches before updating the screen.
2. [The vault](../web/app/phone/vault.ts#L398-L434) compares the stored revision with the one this tab loaded. It encrypts the next snapshot with a fresh, nonextractable AES-GCM key. [The IndexedDB transaction](../web/app/phone/vault.ts#L266-L277) compares the revision again before writing. If either check fails with `changed_elsewhere`, the newer draft stays in place.
3. [The recovery action](../web/app/phone/PhoneApp.tsx#L793-L802) keeps unfinished edits and reads the latest draft. Exporting a copy alone leaves the tab on its old revision. [Separate encrypted storage](../web/app/phone/safety.ts) holds unfinished edits and pending Stop requests. Guest and account workspaces have separate [storage keys](../web/app/phone/PhoneApp.tsx#L242-L262).

If the browser refuses to store the encryption key, leave the form open and choose **Export unfinished job link**. Keep the readable file private. Clearing site data can remove the key needed to recover a saved draft.

## Know which service you’re testing

- **Web.** The [phone view](../web/app/phone/PhoneApp.tsx#L969-L1004) checks PDFs up to 5 MiB in a [worker](../web/app/phone/pdf.ts) and attaches the file to the draft. **Save on this phone** keeps it in the browser. **Save profile online** can upload it to a connected workspace. The [hosted service](../web/server/README.md#authentication-and-account-api) uses D1 for records and R2 for PDF bytes. The older SQLite companion has a separate store.
- **Native apps.** [iPhone](../ios/Sources/CVProfileReader.swift) and [Android](../android/app/src/main/java/org/example/careerfinder/CVTextProfileReader.kt) read CV details on the device. When matching runs, the [Swift](../ios/Sources/CareerDiscovery.swift#L2361-L2384) and [Kotlin](../android/app/src/main/java/org/example/careerfinder/Discovery.kt#L301-L310) clients send role terms to the Saudi feed. The search request leaves the CV file on the phone. See the separate [iPhone](../README.md#iphone) and [Android](../README.md#android) build instructions.

From `web`, run the following checks with local database and object storage bindings and simulated provider responses.

```sh
node tests/rights-scoped-discovery.mjs
node tests/hosted-phone.mjs
node tests/hosted-applications.mjs
```

[Discovery](../web/tests/rights-scoped-discovery.mjs) checks three reasons a list can look empty. General board search returns HTTP 503 with `source_rights_limited`. The separate Saudi feed returns `unconfigured` without its server key. A quota pause returns HTTP 429 with a retry delay. Check the status and `limited` flag before treating an empty list as a completed search.

The [browser](../web/tests/hosted-phone.mjs) and [native API](../web/tests/hosted-applications.mjs) checks print `"result":"PASS"` and `"realEmployerRequests":0`. A saved link, an approved review and a confirmed delivery are separate events. If the outcome is uncertain, [check the receipt](../web/server/README.md#approval-and-bounded-continuation) before considering another attempt.
