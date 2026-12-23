// Adds the bridged controller to navigator.getGamepads(). Load it before your game:
// <script src="http://127.0.0.1:5252/wiiu.js"></script>
;(() => {
  const base = new URL(document.currentScript.src).origin
  const native = navigator.getGamepads.bind(navigator)
  let live = null
  const send = (ms, strength) => fetch(`${base}/rumble`, { method: 'POST', body: `${ms} ${strength}` })
  const vibrationActuator = {
    type: 'dual-rumble',
    effects: ['dual-rumble'],
    // The controller has one motor. Count the light motor for less.
    async playEffect(_, { duration = 0, strongMagnitude = 0, weakMagnitude = 0 } = {}) {
      await send(duration, Math.max(strongMagnitude, weakMagnitude * 0.7))
      return 'complete'
    },
    async reset() {
      await send(0, 0)
      return 'complete'
    },
  }
  // The bridge sends B, A, Y, X. Games prompt for A, B, X, Y, so match the letters.
  const letters = [1, 0, 3, 2]
  const pad = () => ({
    id: 'Wii U Pro Controller (Vendor: 057e Product: 0330)',
    index: 0,
    connected: true,
    mapping: 'standard',
    timestamp: performance.now(),
    axes: live.axes,
    vibrationActuator,
    buttons: Array.from({ length: 17 }, (_, n) => {
      const pressed = !!((live.buttons >> (letters[n] ?? n)) & 1)
      return { pressed, touched: pressed, value: +pressed }
    }),
  })
  // Chrome may list the same controller itself, without usable buttons. Replace it.
  navigator.getGamepads = () => (live ? [pad()] : [...native()].filter((g) => !g?.id.includes('RVL-CNT')))
  const events = new EventSource(`${base}/events`)
  events.onmessage = (event) => {
    const { status, state } = JSON.parse(event.data)
    live = state
    window.dispatchEvent(new CustomEvent('wiiu-status', { detail: { status, connected: !!state } }))
  }
  events.onerror = () => {
    live = null
    window.dispatchEvent(new CustomEvent('wiiu-status', { detail: { status: 'Server not running', connected: false } }))
  }
})()
