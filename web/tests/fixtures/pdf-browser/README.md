# Browser PDF fixtures

The PDFs in this directory use synthetic data. Two are readable and four exercise failure paths. [The manifest](pdf-fixtures.json) lists the expected outcome of each upload. Keep these test files separate from real résumés.

The [browser fixture builder](../../build-pdf-browser-esbuild.mjs) accepts three absolute paths for your web source, a fresh output directory and a fresh upload directory. Keep the generated folders outside the application, use a disposable browser profile and test only against your local preview.
