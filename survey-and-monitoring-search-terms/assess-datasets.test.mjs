import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, writeFileSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { assess, cacheKey, main, parseTsv, runConcurrent, selectPending, validateAssessment } from './assess-datasets.mjs';

test('worker pool bounds concurrent requests and processes every item once', async () => {
  let active = 0;
  let peak = 0;
  const completed = [];
  await runConcurrent(Array.from({ length: 19 }, (_, i) => i), 5, async item => {
    active++;
    peak = Math.max(peak, active);
    await new Promise(resolve => setTimeout(resolve, 5));
    completed.push(item);
    active--;
  });
  assert.equal(peak, 5);
  assert.equal(active, 0);
  assert.deepEqual(completed.toSorted((a, b) => a - b), Array.from({ length: 19 }, (_, i) => i));
});
test('worker pool stops scheduling after failure and drains in-flight saves before rejecting', async () => {
  const saved = [];
  await assert.rejects(runConcurrent([0, 1, 2, 3, 4], 2, async item => {
    if (item === 0) throw new Error('failed request');
    await new Promise(resolve => setTimeout(resolve, 10));
    saved.push(item);
  }), /failed request/);
  assert.deepEqual(saved, [1]);
  await assert.rejects(runConcurrent([], 0, async () => {}), /positive integer/);
});

const dataset = { datasetKey: 'example', description: 'Fixed transects sampled monthly in Denmark, 2020.' };
test('populated-protocol selection excludes blanks and previously assessed keys', () => {
  const rows = [
    { datasetKey: 'old', samplingProtocols: 'transect' },
    { datasetKey: 'new', samplingProtocols: 'net' },
    { datasetKey: 'empty', samplingProtocols: '  ' },
  ];
  const results = new Map([['old-version', { datasetKey: 'old' }]]);
  assert.deepEqual(selectPending(rows, results, 'gpt-5-mini', 500, false, false, true),
    [rows[1]]);
  assert.throws(() => selectPending(rows, results, 'gpt-5-mini', 500, false, true, true),
    /mutually exclusive/);
});
test('missing-protocol selection excludes populated protocols and every previously assessed key', () => {
  const rows = [
    { datasetKey: 'old', samplingProtocols: '' },
    { datasetKey: 'populated', samplingProtocols: 'transect' },
    { datasetKey: 'empty', samplingProtocols: '' },
    { datasetKey: 'whitespace', samplingProtocols: '  ' },
  ];
  const results = new Map([['different-model-or-metadata', { datasetKey: 'old' }]]);
  assert.deepEqual(selectPending(rows, results, 'gpt-5-mini', 500, false, true).map(row => row.datasetKey),
    ['empty', 'whitespace']);
  assert.throws(() => selectPending([dataset], results, 'gpt-5-mini', 500, false, true),
    /requires a samplingProtocols column/);
});
test('random sampling excludes assessed dataset keys even with changed metadata', () => {
  const rows = Array.from({ length: 100 }, (_, i) => ({ datasetKey: String(i), description: 'new metadata' }));
  const results = new Map([['old-cache-key', { datasetKey: '0' }]]);
  const selected = selectPending(rows, results, 'gpt-5-mini', 50, true);
  assert.equal(selected.length, 50);
  assert.equal(new Set(selected.map(row => row.datasetKey)).size, 50);
  assert.ok(selected.every(row => row.datasetKey !== '0'));
  assert.equal(selectPending(rows, results, 'gpt-5-mini', 200, true).length, 99);
});
const positive = () => ({
  assessment: 'fits', reasoning: 'Documented repeated transect survey in a defined area and period.',
  fitScore: 90, decision: 'Yes',
  criteria: {
    biologicalOrganisms: 'supported', systematicCollection: 'supported',
    spatialTemporalScope: 'supported', documentedProtocol: 'supported',
  },
  evidence: ['Fixed transects sampled monthly in Denmark, 2020.'],
});

test('TSV parsing treats quotes literally and preserves empty fields and Unicode', () => {
  assert.deepEqual(parseTsv('\uFEFFdatasetKey\tdescription\nabc\t"Survey" of relev\u00e9s\nxyz\t\n'),
    [{ datasetKey: 'abc', description: '"Survey" of relev\u00e9s' }, { datasetKey: 'xyz', description: '' }]);
});
test('TSV rejects malformed rows and duplicate keys', () => {
  assert.throws(() => parseTsv('datasetKey\tdescription\nx\n'));
  assert.throws(() => parseTsv('datasetKey\tdescription\nx\tone\nx\ttwo\n'));
});
test('valid positive assessment accepted', () => {
  assert.equal(validateAssessment(positive(), dataset).decision, 'Yes');
});
test('missing evidence is uncertainty, not a definitive rejection', () => {
  const value = positive();
  value.criteria.documentedProtocol = 'unknown';
  value.assessment = 'insufficient_evidence';
  value.decision = 'No';
  value.fitScore = 55;
  assert.equal(validateAssessment(value, dataset).assessment, 'insufficient_evidence');
});
test('contradicted criterion requires does_not_fit', () => {
  const value = positive();
  value.criteria.systematicCollection = 'contradicted';
  assert.throws(() => validateAssessment(value, dataset));
  Object.assign(value, { assessment: 'does_not_fit', decision: 'No', fitScore: 20 });
  assert.equal(validateAssessment(value, dataset).decision, 'No');
});
test('invalid scores, inconsistent decisions, and invented quotations rejected', () => {
  for (const change of [{ fitScore: 101 }, { fitScore: 20 }, { decision: 'No' },
    { evidence: ['invented method'] }, { evidence: [] }, { fitScore: '90' }]) {
    assert.throws(() => validateAssessment({ ...positive(), ...change }, dataset));
  }
});
test('cache changes with metadata or model', () => {
  assert.equal(cacheKey(dataset, 'gpt-5-mini'), cacheKey(dataset, 'gpt-5-mini'));
  assert.notEqual(cacheKey(dataset, 'gpt-5-mini'), cacheKey({ ...dataset, fieldNotes: 'new' }, 'gpt-5-mini'));
  assert.notEqual(cacheKey(dataset, 'gpt-5-mini'), cacheKey(dataset, 'other'));
});
const okResponse = () => ({
  ok: true, json: async () => ({
    choices: [{ finish_reason: 'stop', message: { content: JSON.stringify(positive()) } }],
    usage: { prompt_tokens: 100, completion_tokens: 200 }, model: 'test-model',
  }),
});
test('API uses strict schema and returns validated result with usage', async () => {
  const result = await assess(dataset, 'gpt-5-mini', 'test-key', async (url, options) => {
    assert.equal(url, 'https://api.openai.com/v1/chat/completions');
    const body = JSON.parse(options.body);
    assert.equal(body.response_format.json_schema.strict, true);
    assert.equal(body.store, false);
    assert.equal(body.messages[1].content, JSON.stringify(dataset));
    return okResponse();
  });
  assert.equal(result.usage.prompt_tokens, 100);
});
test('transient API failure retried, permanent auth failure surfaced', async () => {
  let calls = 0;
  await assess(dataset, 'gpt-5-mini', 'test-key', async () => {
    calls++;
    return calls === 1 ? { ok: false, status: 429 } : okResponse();
  }, async () => {});
  assert.equal(calls, 2);
  await assert.rejects(assess(dataset, 'gpt-5-mini', 'test-key',
    async () => ({ ok: false, status: 401, headers: new Headers() })), /HTTP 401/);
});
test('truncated responses are never saved as assessments', async () => {
  await assert.rejects(assess(dataset, 'gpt-5-mini', 'test-key', async () => ({
    ok: true, json: async () => ({ choices: [{ finish_reason: 'length' }] }),
  })), /No complete assessment/);
});
test('invalid evidence is corrected and usage includes both calls', async () => {
  let calls = 0;
  const result = await assess(dataset, 'gpt-5-mini', 'test-key', async (url, options) => {
    calls++;
    if (calls === 2) {
      const body = JSON.parse(options.body);
      assert.deepEqual(body.response_format.json_schema.schema.properties.evidence.items.enum,
        [dataset.datasetKey, dataset.description]);
    }
    const response = okResponse();
    const body = await response.json();
    if (calls === 1) body.choices[0].message.content =
      JSON.stringify({ ...positive(), evidence: ['fabricated evidence'] });
    return { ok: true, json: async () => body };
  });
  assert.equal(calls, 2);
  assert.equal(result.usage.prompt_tokens, 200);
  assert.equal(result.usage.completion_tokens, 400);
});
test('resuming a checkpoint restores output without changing input or calling the API', async () => {
  const dir = mkdtempSync(join(tmpdir(), 'survey-assessment-test-'));
  try {
    const input = join(dir, 'input.tsv');
    const output = join(dir, 'output.tsv');
    const text = `datasetKey\tdescription\n${dataset.datasetKey}\t${dataset.description}\n`;
    writeFileSync(input, text);
    writeFileSync(`${output}.jsonl`, `${JSON.stringify({
      cacheKey: cacheKey(dataset, 'gpt-5-mini'), datasetKey: dataset.datasetKey,
      result: positive(), model: 'gpt-5-mini', assessedAt: '2026-01-01T00:00:00Z',
      usage: { prompt_tokens: 100, completion_tokens: 200 },
    })}\n`);
    await main(['--input', input, '--output', output, '--limit', '1']);
    const first = readFileSync(output, 'utf8');
    await main(['--input', input, '--output', output, '--limit', '1']);
    assert.equal(readFileSync(output, 'utf8'), first);
    assert.equal(readFileSync(input, 'utf8'), text);
    assert.equal(first.trimEnd().split('\n').length, 2);
    assert.match(first, /\tfits\t/);
  } finally {
    rmSync(dir, { recursive: true });
  }
});
test('correction schema uses quote-free excerpts that remain verbatim substrings', async () => {
  const row = { ...dataset, fieldNotes: 'Survey using "standard" methods in a fixed plot.' };
  let calls = 0;
  await assess(row, 'gpt-5-mini', 'test-key', async (url, options) => {
    calls++;
    const body = JSON.parse(options.body);
    if (calls === 2) {
      const excerpts = body.response_format.json_schema.schema.properties.evidence.items.enum;
      assert.ok(excerpts.every(value => !value.includes('"')));
      assert.ok(excerpts.every(value => Object.values(row).some(field => field.includes(value))));
    }
    const result = await okResponse().json();
    if (calls === 1) result.choices[0].message.content =
      JSON.stringify({ ...positive(), evidence: ['not verbatim'] });
    return { ok: true, json: async () => result };
  });
  assert.equal(calls, 2);
});
