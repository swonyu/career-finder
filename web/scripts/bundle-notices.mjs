import { readdir } from "node:fs/promises";

// Minification retains some license comments, but a reference to a package's
// LICENSE file is useless after bundling unless we ship the text as well.
export async function bundleNotices(builds, read, extra = []) {
  const directories = new Set(extra.map(name => "node_modules/" + name));
  for (const { metafile } of builds) {
    for (const { inputs } of Object.values(metafile.outputs)) {
      for (const [input, { bytesInOutput }] of Object.entries(inputs)) {
        if (!bytesInOutput || !input.startsWith("node_modules/")) continue;
        const parts = input.split("/");
        const start = parts.lastIndexOf("node_modules") + 1;
        const end = start + (parts[start].startsWith("@") ? 2 : 1);
        directories.add(parts.slice(0, end).join("/"));
      }
    }
  }

  // Multiple nested copies can contribute the same package and license.
  const sections = new Set();
  for (const directory of directories) {
    const { name, version } = JSON.parse(await read(directory + "/package.json"));
    const files = (await readdir(directory)).filter(file => /^(?:licen[cs]e|notice)(?:\.md|\.txt)?$/i.test(file)).sort();
    if (!files.some(file => /^licen/i.test(file))) throw Error("Missing bundled license for " + name);
    const terms = [];
    for (const file of files) {
      const text = (await read(directory + "/" + file)).toString("utf8").trim();
      if (!text) throw Error("Empty bundled notice for " + name);
      terms.push(text);
    }
    sections.add([name + " " + version, ...terms].join("\n\n"));
  }
  const credits = await read("vendor/embedded-notices.txt");
  return [...[...sections].sort(), credits.toString("utf8")].join("\n\n");
}
