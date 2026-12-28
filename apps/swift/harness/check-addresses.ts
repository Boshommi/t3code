// Checks T3Core `Preview.address` and `isSearchTemplate` against the web's address bar.
//   swift build --product t3-parity && node harness/check-addresses.ts
import * as NodeFS from "node:fs";
import * as NodeOS from "node:os";
import * as NodePath from "node:path";
import { isValidSearchUrlTemplate, resolveAddressBarInput } from "@t3tools/shared/preview";
import { runParity } from "./parity.ts";

const texts = [
  "localhost",
  "localhost:5173",
  "localhost:5173/a b",
  "app.localhost/x",
  "127.0.0.1:3000",
  "10.0.0.0/8 vs 172.16.0.0/12",
  "16:9/4:3 ratio",
  "example.com",
  "example.com/path?q=1",
  "www.example.co.uk.",
  "http://example.com",
  "hello",
  "hello world",
  "what is 2+2?",
  "std::vector",
  "re:invent",
  "user@example.com",
  "user:pw@example.com",
  "myhost:8080",
  "myhost:8080/x",
  "//cdn.example.com/x",
  "[::1]:3000",
  "ünïcode straße",
  "a&b=c",
  "node.js",
  "swift (language)",
  "https://example.com/?q=%s",
  "https://%s.example.com/",
  "ftp://example.com/%s",
  "https://example.com/",
  "example.com/%s",
  "http://localhost:8080/%s",
];
const file = NodePath.join(
  NodeFS.mkdtempSync(NodePath.join(NodeOS.tmpdir(), "t3-address-")),
  "texts.json",
);
NodeFS.writeFileSync(file, JSON.stringify(texts));
const actual = runParity("addresses", file) as ReadonlyArray<{ url: string; template: boolean }>;
// `URL` also normalises; the native client leaves that to WebKit.
const href = (url: string | null) => (url && URL.canParse(url) ? new URL(url).href : url);
const resolve = (text: string) => {
  try {
    return resolveAddressBarInput(text);
  } catch {
    return undefined;
  }
};
let failed = 0;
texts.forEach((text, index) => {
  const want = { url: resolve(text), template: isValidSearchUrlTemplate(text) };
  const got = { url: href(actual[index]!.url), template: actual[index]!.template };
  // The web refuses an address that does not parse; WebKit reports it as a failed page here.
  if ((want.url === undefined || got.url === want.url) && got.template === want.template) return;
  failed += 1;
  console.log(
    `FAIL ${JSON.stringify(text)}\n  want ${JSON.stringify(want)}\n  got  ${JSON.stringify(got)}`,
  );
});
console.log(`${texts.length - failed}/${texts.length} address bar inputs match the web`);
process.exit(failed === 0 ? 0 : 1);
