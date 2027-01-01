const assert = require('node:assert/strict');
const vm = require('node:vm');

function runFrontend(code, context) {
  const client = context.Millennium ||
    context.window?.Millennium ||
    context.window?.MILLENNIUM_API?.Millennium;

  assert(client?.callServerMethod, 'Missing frontend test RPC mock');

  const original = client.callServerMethod;

  client.callServerMethod = function(plugin, method, args) {
    if (method === 'GetUpgradeState') {
      assert.equal(plugin, 'PhalkNonSteamLibrary');

      return Promise.resolve({
        ok: true,
        backendComplete: true,
        frontendComplete: true
      });
    }

    if (method === 'CompleteUpgradeFrontend') {
      throw Error('Unexpected upgrade completion in functional test');
    }

    return original.apply(this, arguments);
  };

  return vm.runInNewContext(code, context);
}

module.exports = {runFrontend};