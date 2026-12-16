import * as cote from 'cote'
import * as net from 'net'
import BalenaAudio from 'balena-audio'
import SoundAPI from './SoundAPI'
import SoundConfig from './SoundConfig'
import { constants } from './constants'
import { getBalenaSdk } from './balenaSdk'
import { getDeviceUuid, isBalena } from './platform'
import {
  onPlaybackStreamChanged,
  onPlaybackStreamRemoved,
  onPlaybackStreamsChanged,
  setSnapcastPlaybackState,
  snapcastStatusIsPlaying,
  PlaybackStream
} from './PlaybackState'
import { getBalenaDeviceName, getDefaultRouteIPAddress } from './utils'

const { Bonjour }: any = require('bonjour-service')

// balenaSound core
const config: SoundConfig = new SoundConfig()
// Native installs run PulseAudio on the same host, so loopback is enough
const audioBlock: BalenaAudio = new BalenaAudio(isBalena() ? `tcp:${config.device.ip}:4317` : 'tcp:127.0.0.1:4317')
const soundAPI: SoundAPI = new SoundAPI(config, audioBlock)
config.bindAudioBlock(audioBlock)

// balenaCloud sdk (null when running natively)
const sdk = getBalenaSdk()

// Fleet communication
let discoveryOptions: any = {
  log: false,
  helloLogsEnabled: false,
  statusLogsEnabled: false
}
const fleetPublisher: cote.Publisher = new cote.Publisher({ name: 'balenaSound publisher' }, discoveryOptions)
const fleetSubscriber: cote.Subscriber = new cote.Subscriber({ name: 'balenaSound subscriber' }, discoveryOptions)

init()
async function init() {
  await soundAPI.listen(constants.port)
  const bonjour = new Bonjour({}, (error: Error) => {
    console.error(`mDNS initialization failed: ${error.message}`)
  })
  const deviceUuid = getDeviceUuid()
  if (deviceUuid) {
    const txt: { uuid: string; device_name?: string; ip_address?: string } = { uuid: deviceUuid }
    const deviceName = getBalenaDeviceName()
    if (deviceName) {
      txt.device_name = deviceName
    }
    const deviceAddress = getDefaultRouteIPAddress()
    if (deviceAddress) {
      txt.ip_address = deviceAddress
    }
    bonjour.publish({
      name: deviceName ? `${deviceName}-${deviceUuid}` : `balenaSound-${deviceUuid}`,
      type: 'balenasound',
      port: constants.port,
      txt,
      disableIPv6: true
    })
    console.log(`Advertising balenaSound supervisor over mDNS for ${deviceUuid} at ${txt.ip_address ?? 'interface discovery'}`)
  }
  await audioBlock.listen()
  await syncPlaybackStreams()
  await syncSnapcastPlayback()
  setInterval(() => {
    void syncPlaybackStreams()
    void syncSnapcastPlayback()
  }, 10000).unref()
  await audioBlock.setVolume(constants.volume)

  // For multi room, allow cote to establish connections before sending fleet-sync
  if (config.isMultiRoomEnabled()) {
    await timeout(constants.coteDelay)
    console.log('Joining the fleet, requesting master info with fleet-sync...')
    fleetPublisher.publish('fleet-sync', { type: 'sync', origin: config.device.ip })
  }

  // Periodically sync the fleet
  setInterval(() => {
    if (config.isMultiRoomEnabled()) {
      fleetPublisher.publish('fleet-sync', { type: 'sync', origin: config.device.ip })
    }
  }, constants.multiroom.pollInterval)
}

// Event: "play"
// Source: audio block
// On audio playback, set this server as the multiroom-master
// We check the input sink that receives all audio sources
audioBlock.on('play', async (sink: any) => {
  if (constants.debug) {
    console.log(`[event] Audio block: play`)
    console.log(sink)
  }

  if (config.isMultiRoomServer() && sink.name === constants.inputSink) {
    console.log(`Playback started, announcing ${config.device.ip} as multi-room master!`)
    fleetPublisher.publish('fleet-update', { type: 'master', master: config.device.ip })
  }

  // Temporary usage tracking for balenaHub metrics
  try {
    if (sdk) {
      await sdk.models.device.tags.set(getDeviceUuid()!, 'metrics:play', '')
    }
  } catch (error) {
    console.log(error.message)
  }
})

// Sink-input changes represent source streams (unlike virtual sink state changes).
audioBlock.on('sinkInput', (event: any) => {
  if (event.type === 'remove') {
    onPlaybackStreamRemoved(event.index)
    void syncSnapcastPlayback()
    return
  }
  void audioBlock.getSinkInput(event.index)
    .then((stream: any) => onPlaybackStreamChanged(stream as PlaybackStream))
    .catch((error: Error) => console.error(`Failed to read PulseAudio stream ${event.index}: ${error.message}`))
  void syncSnapcastPlayback()
})

async function syncPlaybackStreams(): Promise<void> {
  try {
    const streams = await audioBlock.getSinkInputs()
    onPlaybackStreamsChanged(streams as PlaybackStream[])
  } catch (error) {
    console.error(`Failed to sync PulseAudio playback streams: ${error.message}`)
  }
}

async function syncSnapcastPlayback(): Promise<void> {
  if (!config.isMultiRoomEnabled()) {
    setSnapcastPlaybackState(false)
    return
  }

  const host = String(config.multiroom.master || config.device.ip)
  try {
    const status = await getSnapcastStatus(host)
    setSnapcastPlaybackState(snapcastStatusIsPlaying(status))
  } catch (_error) {
    setSnapcastPlaybackState(false)
  }
}

function getSnapcastStatus(host: string): Promise<any> {
  return new Promise((resolve, reject) => {
    const socket = net.connect(1705, host)
    let buffer = ''
    let settled = false

    const finish = (callback: () => void) => {
      if (settled) return
      settled = true
      socket.destroy()
      callback()
    }

    socket.setTimeout(2000)
    socket.once('connect', () => {
      socket.write(JSON.stringify({ id: 1, jsonrpc: '2.0', method: 'Server.GetStatus' }) + '\n')
    })
    socket.on('data', (chunk: Buffer) => {
      buffer += chunk.toString()
      let newline = buffer.indexOf('\n')
      while (newline >= 0) {
        const line = buffer.slice(0, newline).trim()
        buffer = buffer.slice(newline + 1)
        if (line) {
          try {
            const message = JSON.parse(line)
            if (message.id === 1) {
              finish(() => resolve(message))
              return
            }
          } catch (_error) {
            // Ignore incomplete or unrelated JSON-RPC lines.
          }
        }
        newline = buffer.indexOf('\n')
      }
    })
    socket.once('timeout', () => finish(() => reject(new Error('Snapcast status timed out'))))
    socket.once('error', (error: Error) => finish(() => reject(error)))
  })
}

// Event: "fleet-update"
// Source: fleet
// If the master server changed, reset multiroom-client service
fleetSubscriber.on('fleet-update', async (data: any) => {
  if (constants.debug) {
    console.log(`[event] fleet: fleet-update`)
    console.log(data)
  }

  if (config.isNewMultiRoomMaster(data.master) && !config.multiroom.forced && !constants.multiroom.disallowUpdates) {
    console.log(`Multi-room master has changed to ${data.master}, restarting snapcast-client...`)
    config.setMultiRoomMaster(data.master)
  }
})

// Event: "fleet-sync"
// Source: fleet
// When it receives this event the multiroom master announces itself as the master
// This happens when a new device joines the fleet but also periodically
fleetSubscriber.on('fleet-sync', (data: any) => {
  if (constants.debug) {
    console.log(`[event] fleet: fleet-sync`)
    console.log(data)
  }

  if (config.isMultiRoomMaster() && data.origin !== config.device.ip) {
    fleetPublisher.publish('fleet-update', { type: 'master', master: config.multiroom.master })
  }
})

async function timeout (delay: number): Promise<void> {
  return new Promise(resolve => setTimeout(resolve, delay))
}