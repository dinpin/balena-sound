/** PulseAudio corked sink inputs are paused; loopback streams are audio routing. */
export interface PlaybackStream {
  index: number
  driverName?: string
  unknown4?: boolean
  properties?: Array<[string, string]>
}

export const activePlaybackStreams = new Set<number>()
let snapcastPlaying = false
let playbackStateKnown = false

const playbackStateListeners = new Set<(playing: boolean | null) => void>()

export function getPlaybackState(): boolean | null {
  if (!playbackStateKnown) {
    return null
  }
  return snapcastPlaying || activePlaybackStreams.size > 0
}

export function subscribePlaybackState(
  listener: (playing: boolean | null) => void
): () => void {
  playbackStateListeners.add(listener)
  return () => playbackStateListeners.delete(listener)
}

function notifyPlaybackState(previousState: boolean | null): void {
  const currentState = getPlaybackState()
  if (currentState !== previousState) {
    playbackStateListeners.forEach((listener) => listener(currentState))
  }
}

function isSnapcastStream(stream: PlaybackStream): boolean {
  const properties = new Map(stream.properties ?? [])
  return [
    properties.get('application.name'),
    properties.get('application.process.binary'),
    properties.get('media.name')
  ].some((value) => /snapclient|snapcast/i.test(value ?? ''))
}

function isPlaybackActive(stream: PlaybackStream): boolean {
  return stream.driverName !== 'module-loopback.c'
    && stream.unknown4 !== true
    && !isSnapcastStream(stream)
}

export function snapcastStatusIsPlaying(status: any): boolean {
  if (!status || !status.result || !status.result.server) {
    return false
  }
  const streams = status.result.server.streams
  return Array.isArray(streams)
    && streams.some((stream: any) =>
      typeof stream.status === 'string'
      && stream.status.toLowerCase() === 'playing'
    )
}

export function setSnapcastPlaybackState(playing: boolean): void {
  const previousState = getPlaybackState()
  snapcastPlaying = playing
  playbackStateKnown = true
  notifyPlaybackState(previousState)
}

export function onPlaybackStreamsChanged(streams: PlaybackStream[]): void {
  const previousState = getPlaybackState()
  activePlaybackStreams.clear()
  streams.forEach((stream) => {
    if (isPlaybackActive(stream)) {
      activePlaybackStreams.add(stream.index)
    }
  })
  playbackStateKnown = true
  notifyPlaybackState(previousState)
}

export function onPlaybackStreamChanged(stream: PlaybackStream): void {
  const previousState = getPlaybackState()
  if (isPlaybackActive(stream)) {
    activePlaybackStreams.add(stream.index)
  } else {
    activePlaybackStreams.delete(stream.index)
  }
  playbackStateKnown = true
  notifyPlaybackState(previousState)
}

export function onPlaybackStreamRemoved(index: number): void {
  const previousState = getPlaybackState()
  activePlaybackStreams.delete(index)
  playbackStateKnown = true
  notifyPlaybackState(previousState)
}
