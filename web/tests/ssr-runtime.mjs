import assert from "node:assert/strict";
import { after, before, test } from "node:test";
import { readFile, readdir, mkdtemp, writeFile, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { createHash } from "node:crypto";
import { fileURLToPath, pathToFileURL } from "node:url";
import path from "node:path";
import { build } from "esbuild";
import { Miniflare, convertV4MiniflareOptions } from "miniflare";
import { configureToolEnvironment } from "../scripts/tool-environment.mjs";
import { assertPublicBundleInputs } from "../scripts/public-bundle-inputs.mjs";
import { ANDROID_SOURCE_URL, IPHONE_SOURCE_URL } from "../app/install-links.ts";

const root = fileURLToPath(new URL("../", import.meta.url));
configureToolEnvironment(root);
const digest = value => createHash("sha256").update(value).digest("hex");
const manifest = JSON.parse(await readFile(new URL("../dist/build-manifest.json", import.meta.url), "utf8"));
const origin = "https://career-finder.example";
let mf;
const bootstrap = html => {
  const matches = [...html.matchAll(/<script id="career-bootstrap" type="application\/json">([\s\S]*?)<\/script>/g)];
  assert.equal(matches.length, 1, "exactly one explicit bootstrap payload");
  return JSON.parse(matches[0][1]);
};
const fetchPage = async (route, headers = {}) => {
  const response = await mf.dispatchFetch(origin + route, { headers, redirect: "manual" });
  const html = await response.text();
  assert.equal(response.status, 200, html.slice(0, 400));
  return { response, html, data: bootstrap(html) };
};
before(async () => {
  assert.equal(manifest.preview, false);
  assert.equal(digest(await readFile(new URL("../dist/server/index.js", import.meta.url))), manifest.server.sha256);
  for (const [name, hash] of Object.entries(manifest.sourceHashes)) assert.equal(digest(await readFile(path.join(root, name))), hash, "build source changed: " + name);
  // Miniflare uses a loopback URL. Only the health probe needs its real service origin.
  const healthOriginAdapter = `
    import worker from "./dist/server/index.js";
    export default {
      fetch(request, env, ctx) {
        const url = new URL(request.url);
        if (url.pathname === "/api/health") {
          const headers = new Headers(request.headers);
          headers.set("host", new URL(${JSON.stringify(origin)}).host);
          request = new Request(${JSON.stringify(origin)} + url.pathname + url.search, new Request(request, { headers }));
        }
        return worker.fetch(request, env, ctx);
      },
    };
  `;
  mf = new Miniflare(convertV4MiniflareOptions({
    modulesRoot: root, modules: [
      { type: "ESModule", path: path.join(root, "ssr-origin-adapter.js"), contents: healthOriginAdapter },
      { type: "ESModule", path: path.join(root, "dist/server/index.js") },
    ], cf: false,
    compatibilityDate: "2026-05-15", compatibilityFlags: ["nodejs_compat"],
    d1Databases: ["DB"], r2Buckets: ["BUCKET"],
    outboundService: async () => { throw Error("SSR acceptance must make no outbound network request."); },
  }));
  await mf.ready;
});
after(async () => { if (mf) await mf.dispose(); });

test("health identifies the exact packaged Worker build", async () => {
  const db = await mf.getD1Database("DB");
  await db.exec("CREATE TABLE IF NOT EXISTS workspaces (id TEXT PRIMARY KEY)");
  const response = await mf.dispatchFetch(origin + "/api/health", {
    headers: { "X-Career-Build": "untrusted" },
  });
  const health = await response.json();
  assert.equal(response.status, 200, JSON.stringify(health));
  assert.equal(health.storage, "ready");
  assert.match(manifest.buildId, /^[a-f0-9]{64}$/);
  assert.equal(health.buildId, manifest.buildId);
});

test("packaged iPhone CV route keeps the page choice and filters both provider URLs", async () => {
  const calls = [];
  const adapter = `
    import worker from "./dist/server/index.js";
    export default {
      fetch(request, env, ctx) {
        const url = new URL(request.url);
        const headers = new Headers(request.headers);
        headers.set("host", new URL(${JSON.stringify(origin)}).host);
        return worker.fetch(new Request(${JSON.stringify(origin)} + url.pathname + url.search,
          new Request(request, { headers })), env, ctx);
      }
    };
  `;
  const runtime = new Miniflare(convertV4MiniflareOptions({
    modulesRoot: root, modules: [
      { type: "ESModule", path: path.join(root, "cv-origin-adapter.js"), contents: adapter },
      { type: "ESModule", path: path.join(root, "dist/server/index.js") },
    ], cf: false, compatibilityDate: "2026-05-15", compatibilityFlags: ["nodejs_compat"],
    d1Databases: ["DB"], bindings: { CAREER_HEADCOUNT_API_KEY: "fictional-key" },
    outboundService: async request => {
      const url = new URL(request.url);
      calls.push({ url, headers: new Headers(request.headers), method: request.method });
      return Response.json({ data: [], next_cursor: url.searchParams.has("cursor") ? null : "next-fixture" });
    },
  }));
  try {
    const db = await runtime.getD1Database("DB");
    const migrations = new URL("../drizzle/", import.meta.url);
    for (const file of (await readdir(migrations)).filter(name => name.endsWith(".sql")).sort()) {
      const sql = await readFile(new URL(file, migrations), "utf8");
      for (const statement of sql.split("--> statement-breakpoint").map(s => s.trim()).filter(Boolean)) {
        await db.prepare(statement).run();
      }
    }
    const path = origin + "/api/discovery/saudi-cv?";
    for (const [pages, omitted] of [[undefined, false], ["3", false], ["2", true], ["2", false]]) {
      // Give each independent case a fresh local quota. Production permits three pages per client per minute.
      await db.prepare("DELETE FROM discovery_rates").run();
      const start = calls.length;
      const titles = ["C++ Developer", "مهندس برمجيات"];
      if (omitted) titles.push("Vera Engineer");
      const response = await runtime.dispatchFetch(path + new URLSearchParams(titles.map(title => ["title", title])), {
        headers: {
          ...(pages ? { "X-Career-Saudi-CV-Pages": pages } : {}),
          "X-Career-User-Id": "synthetic-identity", Cookie: "session=fixture",
        },
      });
      assert.equal(response.status, 200);
      const page = await response.json();
      assert.equal(page.status, "complete");
      assert.equal(page.limited, omitted || pages !== "2");
      const sent = calls.slice(start);
      assert.equal(sent.length, pages === "2" ? 2 : 1);
      for (const [i, call] of sent.entries()) {
        assert.equal(call.method, "GET");
        assert.equal(call.url.origin + call.url.pathname, "https://api.headcountlabs.com/v1/jobs");
        assert.equal(call.url.searchParams.get("title_advanced"), '"C++ Developer" OR "مهندس برمجيات"');
        assert.equal(call.url.searchParams.has("title"), false);
        assert.equal(call.url.searchParams.get("cursor"), i === 0 ? null : "next-fixture");
        assert.equal(call.headers.get("authorization"), "Bearer fictional-key");
        assert.equal(call.headers.has("cookie"), false);
        assert(![...call.headers.keys()].some(key => key.startsWith("x-career-")));
        assert(!decodeURIComponent(call.url.href).includes("Vera"));
      }
      if (sent.length === 2) {
        const expected = new URL(sent[0].url);
        expected.searchParams.set("cursor", "next-fixture");
        assert.equal(sent[1].url.href, expected.href);
      }
    }
    assert.equal((await db.prepare("SELECT count(*) AS n FROM discovery_cache").first()).n, 0);
  } finally {
    await runtime.dispose();
  }
});

test("actual packaged Worker renders all six complete SSR documents in both languages", async () => {
  for (const language of ["en", "ar"]) for (const route of ["/", "/phone", "/connect", "/account", "/privacy", "/support"]) {
    const { response, html, data } = await fetchPage(route, { "Accept-Language": language });
    assert.match(html, /^<!DOCTYPE html>/i);
    assert(html.includes('lang="' + language + '"'));
    assert(html.includes('dir="' + (language === "ar" ? "rtl" : "ltr") + '"'));
    assert.equal(data.page, route);
    assert.equal(data.context.language, language);
    assert.equal(data.context.user, null);
    assert.equal(response.headers.get("cache-control"), "no-store");
    assert.equal(response.headers.get("referrer-policy"), "no-referrer");
    assert.equal(response.headers.get("x-content-type-options"), "nosniff");
    assert.equal(response.headers.get("permissions-policy"), "camera=(), microphone=(), geolocation=()");
    for (const asset of [data.assets.client, data.assets.styles]) assert(html.includes(asset));
    assert.equal(html.includes(data.assets.phoneStyles), true, "bootstrap always declares the same phone stylesheet");
    assert.equal(html.includes('<link rel="stylesheet" href="' + data.assets.phoneStyles + '"'), route === "/" || route === "/phone");
    assert.match(html, /<main\b/);
    assert.match(html, /<\/body><\/html>$/);
  }
});
test("packaged pages describe the CV feed and manual-link route in both languages", async () => {
  const expected = {
    en: {
      privacy: ["derives job-title search terms, including related titles", "does not attach your CV file, saved contact fields", "Employer names and job descriptions are omitted"],
      support: ["Find jobs from my CV on Start", "Coverage is limited to this feed", "In-app employer-board search is currently unavailable"],
      phone: ["Job search options", "source display rights", "Add job link"],
      connect: ["Saving job links and keeping your own records work without signing in"],
      description: "Save job links, track applications, and keep your CV in Career Finder.",
    },
    ar: {
      privacy: ["ويستنتج منها مسميات وظيفية للبحث", "لا يرفق طلب البحث ملف سيرتك الذاتية أو حقول الاتصال المحفوظة", "لا تظهر فيها أسماء جهات العمل أو أوصاف الوظائف"],
      support: ["ابحث عن وظائف بسيرتي الذاتية", "تقتصر التغطية على هذا المصدر", "البحث في صفحات جهات العمل غير متاح داخل التطبيق حاليًا"],
      phone: ["خيارات البحث عن وظائف", "مراجعة حقوق عرض المصادر", "إضافة رابط وظيفة"],
      connect: ["يمكنك حفظ روابط الوظائف والاحتفاظ بسجلاتك دون تسجيل الدخول"],
      description: "احفظ روابط الوظائف وتابع طلبات التوظيف واحتفظ بسيرتك الذاتية في Career Finder.",
    },
  };
  for (const [language, phrases] of Object.entries(expected)) for (const route of ["privacy", "support", "phone", "connect"]) {
    const { html } = await fetchPage("/" + route, { "Accept-Language": language });
    for (const phrase of phrases[route]) assert(html.includes(phrase), language + " /" + route + " lacks " + phrase);
    assert(html.includes('name="description" content="' + phrases.description + '"'));
    assert.doesNotMatch(html, /Search (?:on )?LinkedIn|linkedin\.com\/jobs\/search/);
    if (route === "privacy") assert(!html.includes("The search does not send your CV file, name, email address"));
  }
});

test("iPhone privacy and support explain the native Apple workspace and separate deletion confirmation", async () => {
  for (const [language, phrases] of Object.entries({
    en: ["Sign in with Apple", "Manage Apple sign-in", "Verify with Apple", "five minutes", "employer copies", "Phones and saved CVs", "ten phone connections", "Delete Career Finder account", "30 days", "records file excludes PDFs", "If Apple returns a token"],
    ar: ["تسجيل الدخول باستخدام Apple", "إدارة تسجيل الدخول باستخدام Apple", "تحقّق من هويتك عبر Apple", "خمس دقائق", "نسخ جهات العمل", "الأجهزة والسير الذاتية المحفوظة", "عشرة أجهزة", "حذف حساب Career Finder", "30 يومًا", "لا يشمل ملف السجلات ملفات PDF", "إذا أرسلت Apple رمزًا"],
  })) {
    for (const page of ["privacy", "support"]) {
      const { html } = await fetchPage("/" + page, { "Accept-Language": language });
      for (const phrase of phrases) assert(html.includes(phrase), language + " /" + page + " lacks " + phrase);
      if (language === "ar") {
        for (const fallback of ["For a browser account, use", "For browser sign-in, open", "If you use Apple, verify"]) {
          assert(!html.includes(fallback), "English fragment in Arabic " + page);
        }
        assert(html.includes(page === "privacy" ? "لحسابات المتصفح، استخدم صفحة" : "إذا سجّلت الدخول عبر المتصفح، افتح صفحة"));
      }
      if (page === "privacy") {
        assert(!html.includes("Provider access and refresh tokens are not retained."));
        assert(html.includes(language === "en" ? "temporarily stores an encrypted token" : "رمزًا مشفّرًا مؤقتًا"));
      }
    }
  }
});

test("packaged privacy notice scopes iPhone ads and Google data choices in both languages", async () => {
  const links = [
    "https://adssettings.google.com/",
    "https://policies.google.com/technologies/partner-sites",
    "https://policies.google.com/privacy",
    "https://developers.google.com/admob/ios/privacy/data-disclosure",
  ];
  const expected = {
    en: [
      "Ads in some iPhone versions", "Google AdMob", "after six visible job results",
      "only when a seventh result follows", "five actual impressions per installation",
      "rolling 24-hour period", "non-personalized ads", "device or app identifiers",
      "approximate location inferred from it", "Settings → Ad privacy choices", "programmatic limited ads", "detect invalid traffic",
      "The hosted website and service do not add advertising or third-party analytics",
      "The Android app and iPhone versions without the ad feature do not show ads",
    ],
    ar: [
      "الإعلانات في بعض إصدارات iPhone", "Google AdMob", "بعد ست وظائف ظاهرة",
      "إذا كانت هناك وظيفة سابعة", "خمس مرات ظهور فعلية لكل تثبيت",
      "24 ساعة", "إعلانات غير مخصّصة", "معرّفات الجهاز أو التطبيق",
      "الموقع التقريبي المستنتج منه", "خيارات خصوصية الإعلانات", "الإعلانات المحدودة الآلية", "لرصد الزيارات غير الصالحة",
      "لا يضيف الموقع والخدمة المستضافة إعلانات", "تطبيق Android وإصدارات iPhone",
    ],
  };
  for (const language of ["en", "ar"]) {
    const { html } = await fetchPage("/privacy", { "Accept-Language": language });
    for (const phrase of expected[language]) assert(html.includes(phrase), language + " privacy copy lacks " + phrase);
    for (const link of links) assert(html.includes('href="' + link + '"'), language + " privacy link lacks " + link);
    assert(!html.includes("This deployment does not add advertising"), language + " retained the blanket no-ad claim");
    assert(!html.includes("لا يضيف هذا النشر إعلانات"), language + " retained the blanket Arabic no-ad claim");
  }
});
test("iPhone and Android source trees are linked from both localized setup routes and the phone bundle", async () => {
  for (const language of ["en", "ar"]) for (const route of ["/connect", "/support"]) {
    const { html } = await fetchPage(route, { "Accept-Language": language });
    assert(html.includes('href="' + IPHONE_SOURCE_URL + '"'), language + " " + route + " lacks iPhone source link");
    assert(html.includes('href="' + ANDROID_SOURCE_URL + '"'), language + " " + route + " lacks Android source link");
    assert(html.includes(language === "ar" ? "عرض كود تطبيق iPhone" : "View iPhone source"));
    assert(!html.includes("iPhone distribution is still being prepared"));
    assert(!html.includes("لا يزال توزيع إصدار iPhone قيد الإعداد"));
  }
  const clientAsset = Object.keys(manifest.assets).find(url => /^\/_career\/client-[a-f0-9]+\.js$/.test(url));
  assert(clientAsset, "built phone client asset is missing");
  const clientBundle = await readFile(path.join(root, "dist/client", clientAsset.slice(1)), "utf8");
  assert(clientBundle.includes(IPHONE_SOURCE_URL), "built phone client lacks iPhone source link");
  assert(clientBundle.includes(ANDROID_SOURCE_URL), "built phone client lacks Android source link");
});
test("request-local language preference wins over headers without cross-request state", async () => {
  const responses = await Promise.all(Array.from({ length: 12 }, (_, index) => {
    const language = index % 2 ? "en" : "ar";
    return fetchPage("/support", { Cookie: "career_finder_language=" + language, "Accept-Language": language === "en" ? "ar" : "en" }).then(value => ({ ...value, language }));
  }));
  for (const { data, language } of responses) {
    assert.equal(data.context.language, language);
    assert.equal(data.context.languagePreference, language);
  }
});
test("verified Sites identity stays isolated and internal SSR identity fields grant no authority", async () => {
  const results = await Promise.all(Array.from({ length: 10 }, (_, index) => {
    const id = "synthetic-ssr-" + index;
    return fetchPage("/account", {
      "oai-authenticated-user-id": id, "oai-authenticated-user-email": id + "@example.test",
      "oai-authenticated-user-full-name": encodeURIComponent("Synthetic " + index + " اسم"),
      "oai-authenticated-user-full-name-encoding": "percent-encoded-utf-8",
      "x-career-user-id": "untrusted-internal-field", "x-career-user-email": "untrusted@example.test",
    }).then(result => ({ ...result, id, index }));
  }));
  for (const { data, html, id, index } of results) {
    assert.equal(data.context.user.userId, id);
    assert.equal(data.context.user.displayName, "Synthetic " + index + " اسم");
    assert.equal(data.context.user.method, "chatgpt");
    assert(!html.includes("untrusted@example.test"));
  }
  const noIdentity = await fetchPage("/account", { "x-career-user-id": "untrusted-internal-field", "x-career-user-email": "untrusted@example.test" });
  assert.equal(noIdentity.data.context.user, null);
});
test("invalid browser session renders recovery without falling back to another Sites identity", async () => {
  const { data, html } = await fetchPage("/account", {
    Cookie: "__Host-career-session=invalid-synthetic-session",
    "oai-authenticated-user-id": "other-sites-owner", "oai-authenticated-user-email": "other@example.test",
  });
  assert.equal(data.context.user, null);
  assert(!html.includes("other@example.test"));
  assert(!html.includes("invalid-synthetic-session"));
});
test("bootstrap data roundtrips HTML boundary characters and rejects nonconforming data", async () => {
  const { html, data } = await fetchPage("/account", {
    "oai-authenticated-user-id": "synthetic-text-owner", "oai-authenticated-user-email": "text@example.test",
    "oai-authenticated-user-full-name": encodeURIComponent('A <b> B & C " D\u2028E\u2029اسم'),
    "oai-authenticated-user-full-name-encoding": "percent-encoded-utf-8",
  });
  assert.equal(data.context.user.displayName, 'A <b> B & C " D\u2028E\u2029اسم');
  const payload = html.match(/<script id="career-bootstrap" type="application\/json">([\s\S]*?)<\/script>/)[1];
  assert(!/[<>&\u2028\u2029]/.test(payload));
  const compiled = await build({ entryPoints: [path.join(root, "renderer/bootstrap.ts")], bundle: true, format: "esm", platform: "node", write: false });
  const { parseBootstrap, serializeBootstrap } = await import("data:text/javascript;base64," + Buffer.from(compiled.outputFiles[0].contents).toString("base64"));
  assert.deepEqual(parseBootstrap(serializeBootstrap(data)), data);
  for (const invalid of [
    { ...data, version: 2 },
    { ...data, context: { ...data.context, language: ["en"] } },
    { ...data, context: { ...data.context, user: { ...data.context.user, method: ["chatgpt"] } } },
    { ...data, assets: { ...data.assets, client: "https://example.test/script.js" } },
    { ...data, assets: { ...data.assets, client: data.assets.styles } },
  ]) assert.throws(() => parseBootstrap(JSON.stringify(invalid)));
});
test("minified bundles retain package notices and font terms in the shipped assets", async () => {
  const read = name => readFile(path.join(root, name), "utf8");
  const served = async url => {
    const response = await mf.dispatchFetch(origin + url);
    assert.equal(response.status, 200, url);
    const text = await response.text();
    assert.equal(text, await read("dist/client" + url));
    return text;
  };
  const url = "/third-party-notices.txt";
  const notices = await served(url);
  const server = await read("dist/server/index.js");
  for (const asset of [manifest.document.client, manifest.pdfWorker, manifest.document.styles]) {
    assert((await served(asset)).includes(url), asset);
  }
  for (const file of [
    "react/LICENSE", "react-dom/LICENSE", "scheduler/LICENSE", "lucide-react/LICENSE", "zod/LICENSE",
    "tailwindcss/LICENSE", "pdf-lib/LICENSE.md", "@pdf-lib/standard-fonts/LICENSE.md", "@pdf-lib/upng/LICENSE",
    "pdf-lib/node_modules/pako/LICENSE", "pdf-lib/node_modules/tslib/LICENSE.txt",
  ]) {
    const directory = "node_modules/" + path.dirname(file);
    const pkg = JSON.parse(await read(directory + "/package.json"));
    const license = (await read("node_modules/" + file)).trim();
    const section = pkg.name + " " + pkg.version + "\n\n" + license;
    assert(notices.includes(section), file);
    if (!["scheduler", "tailwindcss"].includes(pkg.name)) assert(server.includes(section), file);
  }
  for (const font of ["/brand/Google-Sans-OFL.txt", "/fonts/Noto-Sans-Arabic-OFL.txt"]) {
    assert(notices.includes(font));
    assert.equal(await served(font), await read("public" + font));
  }
  const jose = (await read("node_modules/jose/LICENSE.md")).trim();
  assert(!notices.includes(jose));
  assert(server.includes(jose));
  assert(server.includes("Copyright (c) 2011 Gary Court"));
  assert(!notices.includes("Copyright (c) 2011 Gary Court"));
  assert(notices.includes("Copyright 2012 Mozilla Foundation"));
  assert(notices.includes("This notice may not be removed or altered from any source distribution."));
  assert.equal(notices.split("Copyright (C) 2014-2017 by Vitaly Puzrin and Andrei Tuputcyn").length, 2);
});
test("public assets are served as exact built bytes with correct methods and MIME types", async () => {
  assert.equal(Object.keys(manifest.assets).length, 23);
  const sellers = await mf.dispatchFetch(origin + "/app-ads.txt");
  assert.equal(sellers.headers.get("content-type"), "text/plain; charset=utf-8");
  assert.equal(await sellers.text(), "# No authorized sellers in the local source preview.\n");
  for (const [url, evidence] of Object.entries(manifest.assets)) {
    const response = await mf.dispatchFetch(origin + url);
    assert.equal(response.status, 200, url);
    assert.equal(response.headers.get("content-type"), evidence.contentType);
    const bytes = Buffer.from(await response.arrayBuffer());
    assert.equal(bytes.length, evidence.bytes, url);
    assert.equal(digest(bytes), evidence.sha256, url);
    const head = await mf.dispatchFetch(origin + url, { method: "HEAD" });
    assert.equal(head.status, 200); assert.equal((await head.arrayBuffer()).byteLength, 0);
    assert.equal(Number(head.headers.get("content-length")), evidence.bytes);
    const cached = await mf.dispatchFetch(origin + url, { headers: { "If-None-Match": response.headers.get("etag") } });
    assert.equal(cached.status, 304);
    const post = await mf.dispatchFetch(origin + url, { method: "POST" });
    assert.equal(post.status, 405); assert.equal(post.headers.get("allow"), "GET, HEAD");
  }
});
test("two rendered images retain semantics, dimensions, lazy loading and asynchronous decoding", async () => {
  const { html } = await fetchPage("/connect");
  const images = [...html.matchAll(/<img\b[^>]*>/g)].map(match => match[0]);
  const icon = images.find(value => value.includes('src="/phone-icon-192.png"'));
  // Provider status is intentionally unresolved during full-page SSR. Exercise
  // the actual artwork component separately rather than forcing auth availability.
  const fixture = await mkdtemp(path.join(tmpdir(), "career-image-ssr-"));
  let googleHTML;
  try {
    const artwork = await build({
      absWorkingDir: root, stdin: { contents: `import React from "react"; import {renderToStaticMarkup} from "react-dom/server"; import GoogleSignInArtwork from "./app/components/GoogleSignInArtwork"; export function render(){return renderToStaticMarkup(React.createElement(GoogleSignInArtwork));}`, resolveDir: root, loader: "tsx" },
      bundle: true, format: "cjs", platform: "node", write: false,
    });
    const entry = path.join(fixture, "artwork.cjs");
    await writeFile(entry, artwork.outputFiles[0].contents);
    googleHTML = (await import(pathToFileURL(entry).href)).render();
  } finally { await rm(fixture, { recursive: true, force: true }); }
  const google = [...googleHTML.matchAll(/<img\b[^>]*>/g)].map(match => match[0]).find(value => value.includes('src="/brand/google-signin-icon.png"'));
  assert(googleHTML.includes('aria-hidden="true"'));
  assert(googleHTML.includes("Sign in with Google"));
  for (const [image, dimension] of [[icon, "42"], [google, "40"]]) {
    assert(image, "rendered original local image");
    for (const attribute of ['alt=""', 'loading="lazy"', 'decoding="async"', 'width="' + dimension + '"', 'height="' + dimension + '"']) assert(image.includes(attribute), attribute);
  }
  assert.match(html, /aria-label="[^"]+"/);
});
test("current CSS, Arabic fonts and hashed production module worker are packaged", async () => {
  const css = await (await mf.dispatchFetch(origin + manifest.document.styles)).text();
  assert(css.includes(".site-header"));
  assert(css.includes("noto-sans-arabic-arabic.woff2"));
  const phoneCSS = await (await mf.dispatchFetch(origin + manifest.document.phoneStyles)).text();
  assert(phoneCSS.includes(".phone-bottom-nav"));
  assert(manifest.pdfInputs.some(value => value.endsWith("app/phone/pdf-validation.worker.ts")));
  assert(manifest.pdfInputs.some(value => value.endsWith("shared/pdf-readability.mjs")));
  assertPublicBundleInputs(manifest.browserInputs);
  assertPublicBundleInputs(manifest.pdfInputs, "PDF worker");
  assert(manifest.assets[manifest.pdfWorker]);
});
test("routing preserves HEAD, explicit 404/405, canonical paths and no source-file serving", async () => {
  const head = await mf.dispatchFetch(origin + "/privacy", { method: "HEAD" });
  assert.equal(head.status, 200); assert.equal(await head.text(), "");
  const canonical = await mf.dispatchFetch(origin + "/phone/?lang=ar", { redirect: "manual" });
  assert.equal(canonical.status, 308); assert.equal(canonical.headers.get("location"), "/phone?lang=ar");
  for (const route of ["/missing", "/.env", "/server/identity.mjs", "/_career/missing.js"]) {
    const response = await mf.dispatchFetch(origin + route);
    assert.equal(response.status, 404, route);
    assert.equal(bootstrap(await response.text()).page, "not-found");
  }
  const post = await mf.dispatchFetch(origin + "/privacy", { method: "POST" });
  assert.equal(post.status, 405); assert.equal(post.headers.get("allow"), "GET, HEAD");
});
test("production Worker preserves service origin rejection and deployment identity", async () => {
  const unknown = await mf.dispatchFetch(origin + "/api/phone/not-a-service");
  // Miniflare dispatch uses its loopback transport origin. The real service
  // correctly rejects it; unchanged hosted-worker tests supply the exact origin.
  assert.equal(unknown.status, 403);
  assert.equal((await unknown.json()).error.code, "host_denied");
  assert.equal(unknown.headers.get("cache-control"), "no-store");
  assert.deepEqual(await readFile(new URL("../dist/.openai/hosting.json", import.meta.url)), await readFile(new URL("../.openai/hosting.json", import.meta.url)));
  const config = JSON.parse(await readFile(new URL("../dist/server/wrangler.json", import.meta.url), "utf8"));
  assert.equal(config.d1_databases[0].binding, "DB");
  assert.equal(config.r2_buckets[0].binding, "BUCKET");
  assert(!("assets" in config));
});

test("explicit request helpers retain safe sign-in and temporary redirect semantics", async () => {
  const compiled = await build({ entryPoints: [path.join(root, "app/chatgpt-auth.ts")], bundle: true, format: "esm", platform: "node", write: false });
  const auth = await import("data:text/javascript;base64," + Buffer.from(compiled.outputFiles[0].contents).toString("base64"));
  const context = { user: null, language: "en", languagePreference: "system" };
  assert.equal(auth.getChatGPTUser(context), null);
  assert.throws(() => auth.requireChatGPTUser("/phone#profile", context), error => error instanceof auth.PageRedirect && error.location === auth.chatGPTSignInPath("/phone#profile"));
  for (const path of ["//example.test", "https://example.test", "/signin-with-chatgpt"]) assert.equal(auth.chatGPTSignInPath(path), auth.chatGPTSignInPath("/"));
  const user = { userId: "synthetic-helper", email: "helper@example.test", fullName: "Synthetic", displayName: "Synthetic", method: "chatgpt" };
  assert.equal(auth.requireChatGPTUser("/account", { ...context, user }), user);
});
