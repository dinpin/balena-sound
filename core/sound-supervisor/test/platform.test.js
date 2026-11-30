'use strict'

const assert = require('assert')
const { isBalena, nativeUnitName, getDeviceUuid } = require('../build/platform')

assert.strictEqual(isBalena({}), false)
assert.strictEqual(isBalena({ BALENA_SUPERVISOR_ADDRESS: 'http://127.0.0.1:48484' }), true)

assert.strictEqual(nativeUnitName('multiroom-client'), 'balena-sound-multiroom-client.service')
assert.strictEqual(nativeUnitName('spotify'), 'balena-sound-spotify.service')
assert.strictEqual(nativeUnitName('stack'), 'balena-sound.target')

assert.strictEqual(getDeviceUuid({ BALENA_DEVICE_UUID: 'abc123' }), 'abc123')

// Without balena the default mode must be multiroom (the Zero 2 W is not special-cased)
delete process.env.BALENA_SUPERVISOR_ADDRESS
delete process.env.SOUND_MODE
const { defaultMode } = require('../build/constants')
assert.strictEqual(defaultMode(), 'MULTI_ROOM')

console.log('Platform tests passed')
