import assert from "node:assert/strict";
import fs from "node:fs";
import { performance } from "node:perf_hooks";

const [origin, fixturesPath, photoPath, expectedPath, iterationArg] = process.argv.slice(2);
assert.match(origin, /^http:\/\/127\.0\.0\.1:\d+$/);
const iterations = Number(iterationArg);
assert.ok(Number.isInteger(iterations) && iterations >= 2 && iterations <= 30);
const fixtures = JSON.parse(fs.readFileSync(fixturesPath));
const photo = new Blob([fs.readFileSync(photoPath)], { type: "image/png" });
const started = Date.now();
const levels = [1, 5, 10, 20];
const baseline = {};
let currentLevel;
let sequence = 0;

async function perform(samples, operation, account, path, options, verify) {
  const start = performance.now();
  const requestID = `solarcube-load-${started}-${currentLevel}-${++sequence}`;
  let error;
  try {
    const response = await fetch(new URL(path, origin), {
      ...options, redirect: "manual", signal: AbortSignal.timeout(10_000),
      headers: {
        Cookie: Object.entries(account.cookies).map(([name, value]) => `${name}=${value}`).join("; "),
        "X-Request-ID": requestID, ...options?.headers
      }
    });
    for (const header of response.headers.getSetCookie()) {
      const pair = header.split(";")[0];
      const equals = pair.indexOf("=");
      account.cookies[pair.slice(0, equals)] = pair.slice(equals + 1);
    }
    const body = Buffer.from(await response.arrayBuffer());
    verify(response, body);
  } catch (problem) {
    error = problem.message;
    process.stderr.write(`${requestID} ${operation}: ${error}\n`);
  }
  const records = samples[operation] ??= [];
  records.push({ ms: performance.now() - start, error });
  return !error;
}

function report(phase, samples, beginning, startedAt) {
  const seconds = (performance.now() - beginning) / 1000;
  return Object.entries(samples).map(([operation, records]) => {
    const successful = records.filter(record => !record.error).map(record => record.ms).sort((a, b) => a - b);
    const summary = {
      phase, concurrency: currentLevel, operation, started_at: startedAt, ended_at: new Date().toISOString(),
      attempts: records.length, successes: successful.length,
      p95_ms: successful.length ? Number(successful[Math.ceil(successful.length * 0.95) - 1].toFixed(1)) : null,
      error_pct: Number((100 * (records.length - successful.length) / records.length).toFixed(2)),
      successful_ops_per_sec: Number((successful.length / seconds).toFixed(2))
    };
    console.log(JSON.stringify(summary));
    return summary;
  });
}

function pressure(summaries) {
  for (const item of summaries) {
    if (currentLevel === 1) baseline[item.operation] = item.p95_ms;
    if (item.error_pct >= 1 || (item.p95_ms > 750 && item.p95_ms > 5 * baseline[item.operation])) {
      console.error(`Stopping escalation at ${currentLevel} users due to ${item.operation} pressure.`);
      if (item.error_pct >= 1) process.exitCode = 1;
      return true;
    }
  }
  return false;
}

const users = fixtures.users.map(account => ({ ...account, completed: false, checklist_saves: 0, uploads: 0 }));
function formToken(html, action) {
  for (const form of html.matchAll(/<form\b[^>]*\baction="([^"]+)"[^>]*>([\s\S]*?)<\/form>/g)) {
    if (form[1] === action) {
      return form[2].match(/name="authenticity_token" value="([^"]+)"/)?.[1];
    }
  }
}

for (currentLevel of [0, ...levels]) {
  const warmup = currentLevel === 0;
  const active = users.slice(0, warmup ? 1 : currentLevel);
  const repetitions = warmup ? 2 : iterations;
  const samples = {};
  const beginning = performance.now();
  const startedAt = new Date().toISOString();
  await Promise.all(active.map(async account => {
    for (let iteration = 0; iteration < repetitions; iteration++) {
      const checklistPath = `/jobs/${account.job}/checklist_items/${account.item}`;
      const uploadPath = `/jobs/${account.job}/evidence_photos`;
      let checklistToken;
      let uploadToken;
      if (!await perform(samples, "job_open", account, `/jobs/${account.job}`, {}, (response, body) => {
        assert.equal(response.status, 200);
        assert.ok(body.includes(account.marker));
        const html = body.toString();
        checklistToken = formToken(html, checklistPath);
        uploadToken = formToken(html, uploadPath);
        assert.ok(checklistToken && uploadToken, "No CSRF tokens on checklist and upload forms");
      })) break;

      const complete = !account.completed;
      if (!await perform(samples, "checklist_save", account, checklistPath, {
        method: "POST", headers: { Origin: origin, Accept: "text/vnd.turbo-stream.html" },
        body: new URLSearchParams({ _method: "patch", authenticity_token: checklistToken, state: complete ? "complete" : "pending" })
      }, (response, body) => {
        assert.equal(response.status, 200);
        assert.match(response.headers.get("Content-Type"), /turbo-stream/);
        assert.ok(body.includes(`target="checklist_item_${account.item}"`));
        assert.ok(body.includes(complete ? "Reopen" : "Mark complete"));
      })) break;
      account.completed = complete;
      account.checklist_saves++;

      const form = new FormData();
      form.set("authenticity_token", uploadToken);
      form.set("photo", photo, "synthetic.png");
      if (!await perform(samples, "photo_upload", account, uploadPath, {
        method: "POST", headers: { Origin: origin }, body: form
      }, response => {
        assert.equal(response.status, 303);
        assert.equal(new URL(response.headers.get("Location"), origin).pathname, `/jobs/${account.job}`);
      })) break;
      account.uploads++;
    }
  }));
  fs.writeFileSync(expectedPath, JSON.stringify(users.map(({ job, item, completed, checklist_saves, uploads }) => ({ job, item, completed, checklist_saves, uploads }))));
  if (warmup && Object.values(samples).flat().some(record => record.error)) {
    process.exitCode = 1;
    break;
  }
  if (!warmup && pressure(report("mixed", samples, beginning, startedAt))) break;

  const pdfSamples = {};
  const pdfBeginning = performance.now();
  const pdfStartedAt = new Date().toISOString();
  await Promise.all(active.map(async () => {
    const account = { cookies: { ...fixtures.report_cookies } };
    for (let iteration = 0; iteration < repetitions; iteration++) {
      if (!await perform(pdfSamples, "handover_pdf", account, `/jobs/${fixtures.report_job}/handover.pdf`, {}, (response, body) => {
        assert.equal(response.status, 200);
        assert.equal(response.headers.get("Content-Type"), "application/pdf");
        assert.ok(body.subarray(0, 5).equals(Buffer.from("%PDF-")));
      })) break;
    }
  }));
  if (warmup && Object.values(pdfSamples).flat().some(record => record.error)) {
    process.exitCode = 1;
    break;
  }
  if (!warmup && pressure(report("pdf", pdfSamples, pdfBeginning, pdfStartedAt))) break;
}
