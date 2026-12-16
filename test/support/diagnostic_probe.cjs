const { join } = require('node:path');

module.exports = (packages, frame) => {
  const dir = join(packages, 'playwright/src/matchers');
  const { ExpectError, formatMatcherMessage } = require(join(dir, 'matcherHint.ts'));
  const { toBeTruthy } = require(join(dir, 'toBeTruthy.ts'));
  const plain = text => text;
  const utils = { DIM_COLOR: plain, RECEIVED_COLOR: plain, EXPECTED_COLOR: plain };

  return {
    formatMatcherMessage: details => formatMatcherMessage(utils, details),
    async visibility(description, isNot, response, custom) {
      const state = { utils, isNot, timeout: 500 };
      const locator = frame.locator('#save').describe(description);
      const result = await toBeTruthy.call(state, 'toBeVisible', locator, 'Locator', 'visible', '', async () => response);
      const message = result.message();
      const error = result.pass === isNot ? new ExpectError({ ...result, message }, custom, []).message : null;
      return [result.pass, result.expected, message, error];
    },
  };
};
