// Lets a check import the web app's own modules: `await import(`${webSrc}…`)` after importing this.
import * as NodeFS from "node:fs";
import * as NodeModule from "node:module";

// The Markdown parser is a WebAssembly package none of these rules call, so it is stubbed out.
const markdownStub = `data:text/javascript,${encodeURIComponent(
  [
    ...NodeFS.readFileSync(
      new URL("../../web/src/markdown/wordsHast.ts", import.meta.url),
      "utf8",
    ).matchAll(/^export function (\w+)/gm),
  ]
    .map((match) => `export const ${match[1]} = () => { throw new Error("stub"); };`)
    .join("\n"),
)}`;
export const webSrc = new URL("../../web/src/", import.meta.url).href;
await import(new URL("../../../packages/shared/src/testing/i18n.ts", import.meta.url).href);
NodeModule.register(
  "data:text/javascript," +
    encodeURIComponent(`
      export async function resolve(specifier, context, next) {
        if (specifier.startsWith("~/")) specifier = ${JSON.stringify(webSrc)} + specifier.slice(2);
        if (specifier.endsWith("/wordsHast")) return { url: ${JSON.stringify(markdownStub)}, shortCircuit: true };
        if (/^(\\.|file:)/.test(specifier) && !/\\.[cm]?[jt]s$/.test(specifier)) {
          for (const end of [".ts", ".tsx"]) try { return await next(specifier + end, context); } catch {}
        }
        if (specifier.startsWith("@pierre/diffs")) context = { ...context, parentURL: ${JSON.stringify(webSrc)} + "main.tsx" };
        return next(specifier, context);
      }`),
);
