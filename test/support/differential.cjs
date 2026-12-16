const { readFileSync } = require('node:fs');
const { registerHooks } = require('node:module');
const { join } = require('node:path');
const [bundle, packages, path] = process.argv.slice(2);
const { iso, inprocess, utils } = require(bundle);
const { stripVTControlCharacters } = require('node:util');

// Node strips types but needs explicit extensions and the upstream alias.
registerHooks({
  resolve(specifier, context, next) {
    if (specifier === '@utils/stackTrace')
      specifier = join(packages, 'utils/stackTrace.ts');
    if (['./matcherHint', './env', './debug'].includes(specifier))
      specifier += '.ts';
    return next(specifier, context);
  },
});
const protocol = require(join(packages, 'protocol/src/serializers.ts'));
const utility = require(join(packages, 'isomorphic/utilityScriptSerializers.ts'));
const pw = inprocess.playwright;
// Locator construction needs a real client Frame, but no server-side page.
const frame = pw._connection._createRemoteObject(pw._guid, 'Frame', 'fixture', { name: '', url: 'about:blank', loadStates: [] });
const handle = pw._connection._createRemoteObject(pw._guid, 'JSHandle', 'handle', { preview: 'fixture' });

const calls = {
  ...iso,
  ...require('./diagnostic_probe.cjs')(packages, frame),
  composedLocators(text, exact, languages) {
    const main = frame.locator('main');
    const label = frame.getByLabel(text, { exact });
    const locators = [
      main.getByTestId(text).getByText(text, { exact }).first(),
      main.getByTitle(text).getByAltText(text, { exact }).last(),
      main.filter({ has: label, visible: false }).getByPlaceholder(text, { exact }),
      main.filter({ hasNotText: text, hasNot: label }).nth(2),
      main.and(label).or(frame.getByText(text)),
      main.getByRole('button', { name: text, exact, disabled: false, includeHidden: true }),
      main.getByRole('heading', { description: text, level: 2, exact }),
    ];
    return locators.map(l => [l._selector, ...languages.map(lang => iso.asLocator(lang, l._selector))]);
  },
  headers(headers, ...separators) {
    const array = iso.headersObjectToArray(headers, ...separators);
    const split = iso.splitSetCookieHeader(array);
    return [array, split, iso.headersArrayToObject(split, false), iso.headersArrayToObject(split, true)];
  },
  frames(text) {
    const { anyFrame, chunks } = iso.splitSelectorByFrame(text);
    return [anyFrame, chunks.map(c => [iso.stringifySelector(c), iso.stringifySelector(c, true)])];
  },
  navigation(base, url, pattern) {
    const resolved = iso.constructURLBasedOnBaseURL(base, url);
    const call = { type: 'Frame', method: 'goto', params: { url: resolved } };
    return [resolved, iso.urlMatches(base, resolved, pattern), iso.renderFullTitleForCall(call)];
  },
  describeCall(call, language) {
    return [iso.renderFullTitleForCall(call, language), iso.renderParamsForCall(call, language) ?? null];
  },
  async post(url, options) {
    const request = await inprocess.playwright.request.newContext();
    const connection = request._connection;
    const send = connection.onmessage;
    let wire;
    connection.onmessage = message => {
      if (message.method === 'fetch') {
        const { method, params, metadata } = message;
        // The in-process transport keeps Buffers; the pipe sends base64.
        wire = [method, { ...params }, metadata.timeout];
        if (params.postData)
          wire[1].postData = params.postData.toString('base64');
      }
      send(message);
    };
    try {
      const response = await request.post(url, options);
      return [wire, response.ok(), response.status(), response.statusText(), await response.json()];
    } catch (error) {
      if (!error.message.startsWith('apiRequestContext.post: '))
        throw error;
      return [wire ?? null, error.message];
    } finally {
      connection.onmessage = send;
      await request.dispose();
    }
  },
  snapshot(mime, actual, expected) {
    const result = utils.getComparator(mime)(actual, Buffer.from(expected), {});
    return result ? stripVTControlCharacters(result.errorMessage) : null;
  },
  async evaluate(reply) {
    const connection = pw._connection;
    const send = connection.onmessage;
    let wire;
    connection.onmessage = ({ id, method, params }) => {
      // Elixir always sends source strings, so omits isFunction: false.
      if (params.isFunction === false)
        delete params.isFunction;
      wire = [method, params];
      setImmediate(() => connection.dispatch({ id, ...reply }));
    };
    try {
      const arg = reply.result && protocol.parseSerializedValue(reply.result.value);
      const value = await handle.evaluate('(_, arg) => arg', arg);
      return [wire, value, utility.serializeAsCallArgument(value, v => ({ fallThrough: v }))];
    } catch (error) {
      if (!reply.error || !wire)
        throw error;
      // The bundle disambiguates same-named classes with numeric suffixes.
      const type = error.constructor.name.replace(/\d+$/, '');
      return [wire, type, error.name, error.code, stripVTControlCharacters(error.message)];
    } finally {
      connection.onmessage = send;
    }
  },
};

const inputs = JSON.parse(readFileSync(path, 'utf8'), (_, v) =>
  v?.$regexp ? new RegExp(...v.$regexp) : v);
async function run() {
  const results = [];
  for (const [method, ...args] of inputs) {
    try {
      results.push({ returned: await calls[method](...args) });
    } catch (error) {
      if (!(error instanceof iso.InvalidSelectorError))
        throw error;
      results.push({ rejected: error.message });
    }
  }
  return results;
}
run().then(results => process.stdout.write(JSON.stringify(results, (_, value) => {
  if (value instanceof RegExp)
    return { regexp: [value.source, value.flags] };
  if (typeof value === 'bigint')
    return { bigint: String(value) };
  if (value === undefined)
    return { js: 'undefined' };
  if (Object.is(value, -0))
    return { js: '-0' };
  if (typeof value === 'number' && !Number.isFinite(value))
    return { js: String(value) };
  // The shortest round-tripping decimal can hide rounding vs an Elixir integer.
  if (Number.isInteger(value) && !Number.isSafeInteger(value))
    return JSON.rawJSON(BigInt(value).toString());
  return value;
})));
