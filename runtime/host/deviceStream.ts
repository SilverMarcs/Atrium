// T3's device stream in a web view the size of the device's screen. Diffs
// draws the bezel and the controls around it.
import { createDeviceStreamClient } from '../t3/packages/client-runtime/src/device/stream.ts'
import { captureDeviceScreenshot } from '../t3/packages/client-runtime/src/device/screenshot.ts'

const orientations = ['portrait', 'landscape_left', 'portrait_upside_down', 'landscape_right'] as const
// Hardware buttons on HID's consumer page. serve-sim's names for them, which
// T3 sends, do nothing on iOS 27 but for Home.
const homeUsage = 0x40
const usages = { power: 0x30, siri: 0xcf, volumeUp: 0xe9, volumeDown: 0xea }
let lastHome = 0
let client: ReturnType<typeof createDeviceStreamClient>
let target, screen

// serve-sim sends the upright framebuffer however the device is held.
const quarterTurns = () => target.platform !== 'ios' || !screen || screen.width > screen.height
  ? 0 : Math.max(orientations.indexOf(screen.orientation), 0)

// build.ts has the stream client pass these on as they are.
const pressUsage = ({ page, usage, phase = 'press' }) =>
  client.pressButton({ page, usage, phase } as any)

// A second press soon after the first opens the app switcher.
function pressHome() {
  const isDouble = Date.now() - lastHome < 400
  lastHome = isDouble ? 0 : Date.now()
  if (!isDouble) return client.pressButton({ button: 'home' } as any)
  const press = () => pressUsage({ page: 0x0c, usage: homeUsage })
  press()
  setTimeout(press, 120)
}

export function command(input) {
  switch (input.type) {
    case 'button':
      if (target.platform !== 'ios') client.pressButton(input.button)
      else if (input.button === 'home') pressHome()
      else pressUsage({ page: 0x0c, usage: usages[input.button] })
      return
    case 'usage': return pressUsage(input)
    case 'fold': return client.controlDuo({ control: 'pose', value: input.pose })
    case 'rotate': {
      const held = Math.max(orientations.indexOf(screen?.orientation), 0)
      const value = orientations[(held + (input.clockwise ? 1 : 3)) % 4]
      if (screen?.supportsHingeAngle) client.controlDuo({ control: 'orientation', value })
      else client.setOrientation(value)
    }
  }
}

/** The screen as a base64 PNG, turned the way the device is. */
export async function screenshot() {
  let png = await captureDeviceScreenshot(target, new AbortController().signal)
  const image = await createImageBitmap(png)
  const turns = quarterTurns()
  if (turns && image.width <= image.height) {
    const sideways = turns % 2 === 1
    const canvas = new OffscreenCanvas(sideways ? image.height : image.width, sideways ? image.width : image.height)
    const context = canvas.getContext('2d')
    context.translate(canvas.width / 2, canvas.height / 2)
    context.rotate(turns * Math.PI / 2)
    context.drawImage(image, -image.width / 2, -image.height / 2)
    png = await canvas.convertToBlob({ type: 'image/png' })
  }
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(String(reader.result).split(',')[1])
    reader.onerror = () => reject(reader.error)
    reader.readAsDataURL(png)
  })
}

export function start(configuration) {
  target = configuration
  const post = message => window.ReactNativeWebView.postMessage(JSON.stringify(message))
  const { documentElement: root, body } = document
  Object.assign(root.style, { height: '100%', overflow: 'hidden', background: '#000' })
  Object.assign(body.style, {
    margin: 0, height: '100%', overflow: 'hidden', outline: 'none', userSelect: 'none', webkitUserSelect: 'none',
    touchAction: 'none', cursor: 'default',
  })
  body.tabIndex = 0
  body.setAttribute('role', 'application')
  body.setAttribute('aria-label', configuration.labels.screen)
  const canvas = document.createElement('canvas')
  const image = document.createElement('img')
  image.draggable = false
  image.hidden = true
  body.replaceChildren(canvas, image)

  function layout() {
    const turns = quarterTurns()
    const sideways = turns % 2 === 1
    for (const media of [canvas, image]) Object.assign(media.style, {
      position: 'fixed', left: '50%', top: '50%', pointerEvents: 'none',
      width: sideways ? '100vh' : '100vw', height: sideways ? '100vw' : '100vh',
      transform: `translate(-50%, -50%) rotate(${turns * 90}deg)`,
    })
  }
  layout()

  client = createDeviceStreamClient(configuration, canvas, {
    onStatus: (status, detail) => post({ type: 'status', status, detail }),
    onScreen(next) {
      screen = next
      layout()
      const { width, height, screenId, supportsHingeAngle } = next
      post({ type: 'screen', width, height, quarterTurns: quarterTurns(), isFoldable: !!supportsHingeAngle,
        isInner: !!supportsHingeAngle && screenId !== 1 })
    },
    onMjpegFallback() { canvas.hidden = true; image.hidden = false },
    onCanvasVideo() { canvas.hidden = false; image.hidden = true },
    onUnauthorized: () => post({ type: 'unauthorized' }),
    onInputConnected(connected) {
      if (!connected) release()
      post({ type: 'input', connected })
    },
  })
  client.setMjpegImage(image)

  // One finger: the pointer's, or the trackpad's while scrolling.
  let finger: { x: number; y: number; pointer?: number }
  let scrollEnd
  const fraction = value => Math.min(1, Math.max(0, value))
  const point = event => ({ x: fraction(event.clientX / innerWidth), y: fraction(event.clientY / innerHeight) })
  function lift() {
    clearTimeout(scrollEnd)
    if (finger) client.sendTouch('end', finger.x, finger.y)
    finger = undefined
  }
  function touch(event) {
    lift()
    finger = { ...point(event), pointer: event.pointerId }
    client.sendTouch('begin', finger.x, finger.y)
  }
  body.addEventListener('pointerdown', event => {
    if (event.button !== 0) return
    body.setPointerCapture(event.pointerId)
    touch(event)
  })
  body.addEventListener('pointermove', event => {
    if (finger?.pointer !== event.pointerId) return
    Object.assign(finger, point(event))
    client.sendTouch('move', finger.x, finger.y)
  })
  for (const name of ['pointerup', 'pointercancel'] as const) body.addEventListener(name, event => {
    if (finger?.pointer === event.pointerId) lift()
  })
  // Scrolling drags a finger from under the pointer. It starts over when it
  // runs out of screen, and lifts once the scroll ends.
  addEventListener('wheel', event => {
    event.preventDefault()
    if (finger?.pointer != null) return
    const step = event.deltaMode ? 16 : 1
    const moved = { x: -event.deltaX * step / innerWidth, y: -event.deltaY * step / innerHeight }
    const outside = value => value < 0.02 || value > 0.98
    if (!finger || outside(finger.x + moved.x) || outside(finger.y + moved.y)) touch(event)
    finger.x = fraction(finger.x + moved.x)
    finger.y = fraction(finger.y + moved.y)
    client.sendTouch('move', finger.x, finger.y)
    clearTimeout(scrollEnd)
    scrollEnd = setTimeout(lift, 150)
  }, { passive: false })

  const held = new Map<string, KeyboardEvent>()
  function release() {
    lift()
    for (const event of held.values()) client.sendKey(event, 'up')
    held.clear()
  }
  // ⌘ shortcuts for the simulator. The app's menus take the others.
  const editing = new Set(['KeyA', 'KeyB', 'KeyC', 'KeyF', 'KeyI', 'KeyU', 'KeyV', 'KeyX', 'KeyZ',
    'Enter', 'Backspace', 'ArrowUp', 'ArrowDown'])
  addEventListener('keydown', event => {
    const { code, metaKey, shiftKey } = event
    if (metaKey && !code.startsWith('Meta')) {
      if (code === 'KeyH' && shiftKey) command({ type: 'button', button: 'home' })
      else if (code === 'ArrowLeft' || code === 'ArrowRight') command({ type: 'rotate', clockwise: code === 'ArrowRight' })
      else if (editing.has(code)) {
        // macOS never reports these keys coming up while ⌘ is down.
        client.sendKey(event, 'down')
        client.sendKey(event, 'up')
      } else return
      return event.preventDefault()
    }
    event.preventDefault()
    // iOS repeats a held key itself.
    if (event.repeat) return
    held.set(code, event)
    client.sendKey(event, 'down')
  })
  addEventListener('keyup', event => {
    if (held.delete(event.code)) client.sendKey(event, 'up')
  })
  addEventListener('blur', release)
  addEventListener('pagehide', () => client.stop(), { once: true })
  client.start()
}
