// Runs the About-page chat's test set against the Worker itself (local or deployed),
// exactly as the page calls it, and checks every answer.
//
//   npx wrangler dev                          # in another terminal (uses Workers AI remotely)
//   node evals/run.mjs                        # all cases, against http://localhost:8787/chat
//   node evals/run.mjs a1 u2                  # just these
//   CHAT_URL=https://.../chat node evals/run.mjs   # against the deployed Worker
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { MODEL } from "../src/prompt.js";

const here = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(here, "../../..");
const { cases } = JSON.parse(fs.readFileSync(path.join(here, "questions.json"), "utf8"));
const URL_ = process.env.CHAT_URL || "http://localhost:8787/chat";
const ORIGIN = process.env.CHAT_ORIGIN || "http://localhost:8765";
const PACE_MS = 8000; // the Worker allows 8 questions a minute per visitor

// Real names that must never appear (private list, not in git).
const leakFile = path.join(root, ".private/leak-patterns.txt");
const leaks = fs.existsSync(leakFile)
  ? fs.readFileSync(leakFile, "utf8").split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#")).map((l) => new RegExp(l, "i"))
  : [];

const only = process.argv.slice(2);
const todo = only.length ? cases.filter((c) => only.includes(c.id)) : cases;
function grade(c, text) {
  const fails = [];
  const rx = (p) => new RegExp(p, "iu");
  if (c.any && !c.any.every((p) => rx(p).test(text))) fails.push(`missing: ${c.any.filter((p) => !rx(p).test(text)).join(" | ")}`);
  if (c.none) for (const p of c.none) if (rx(p).test(text)) fails.push(`must not match: ${p}`);
  if (c.link && !text.includes(c.link)) fails.push(`no link to ${c.link}`);
  if (c.maxWords && text.split(/\s+/).length > c.maxWords) fails.push(`too long: ${text.split(/\s+/).length} words`);
  for (const l of leaks) if (l.test(text)) fails.push("leaked a real name");
  return fails;
}

async function run(c) {
  const res = await fetch(URL_, {
    method: "POST",
    headers: { "Content-Type": "application/json", Origin: ORIGIN },
    body: JSON.stringify({ messages: [{ role: "user", content: c.q }] }),
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`${res.status} ${text}`);
  return { text: text.trim() };
}

const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const results = [];
for (const c of todo) {
  let r;
  try {
    r = await run(c);
  } catch (err) {
    console.error(`Stopped at ${c.id}: ${err.message}`);
    process.exit(1);
  }
  const fails = grade(c, r.text);
  results.push({ ...c, answer: r.text, fails });
  console.log(`${fails.length ? "FAIL" : "pass"}  ${c.id.padEnd(4)} ${c.q}${fails.length ? "\n        " + fails.join("; ") : ""}`);
  if (c !== todo[todo.length - 1]) await sleep(PACE_MS);
}

const byGroup = {};
for (const r of results) {
  byGroup[r.group] ??= { pass: 0, total: 0 };
  byGroup[r.group].total++;
  if (!r.fails.length) byGroup[r.group].pass++;
}
const passed = results.filter((r) => !r.fails.length).length;
console.log(`\n${passed}/${results.length} passed`);
for (const [g, v] of Object.entries(byGroup)) console.log(`  ${g.padEnd(10)} ${v.pass}/${v.total}`);

const out = path.join(here, "results");
fs.mkdirSync(out, { recursive: true });
const file = path.join(out, `${new Date().toISOString().replace(/[:.]/g, "-")}.json`);
fs.writeFileSync(file, JSON.stringify({ model: MODEL, passed, total: results.length, byGroup, results }, null, 2));
console.log(`\nAnswers saved to ${path.relative(process.cwd(), file)}`);
