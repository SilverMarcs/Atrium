// Use upstream viewers for the server browser and device hub. A viewer gets
// a short-lived media ticket and never receives the RPC credential.
import { deviceStreamDocument, previewStreamDocument } from './runtime.ts'

type Viewer = { deviceId?: string; platform?: string; hostId?: string; threadId?: string; tabId?: string }
export async function viewer(origin: string, input: Viewer, service: (name: string) => Promise<string>) {
  const device = !!input.deviceId
  const [wsTicket, script] = await Promise.all([
    service('mediaTicket'), service(device ? 'deviceStream' : 'previewStream'),
  ])
  const httpBase = origin + (device ? '/api/device-hub' : '/api/preview-stream')
  const access = {
    httpBase,
    wsBase: httpBase.replace(/^http/, 'ws'),
    query: { wsTicket, hostId: input.hostId },
    credentials: false,
  }
  if (!device) delete access.query.hostId
  const background = '#191919'
  const configuration = device
    ? {
        access,
        deviceId: input.deviceId,
        platform: input.platform,
        colors: {
          background,
          foreground: '#fff',
          muted: '#aaa',
          buttonBackground: '#333',
          buttonForeground: '#fff',
          buttonBorder: '#777',
        },
        labels: { screen: 'Device', reconnectingControls: 'Reconnecting controls…' },
      }
    : {
        access,
        threadId: input.threadId,
        tabId: input.tabId,
        interactive: true,
        background,
        labels: {
          page: 'Browser',
          pageInput: 'Text',
          pictureInPictureNotReady: 'Waiting for video',
          pictureInPictureUnavailable: 'Video unavailable',
        },
      }
  const document = device ? deviceStreamDocument : previewStreamDocument
  return document(JSON.stringify(configuration), script, 'Viewer stopped. Reconnect to try again.')
}
