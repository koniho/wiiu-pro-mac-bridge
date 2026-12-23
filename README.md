# Wii U Pro Controller bridge for Mac

Use a Wii U Pro Controller (WUP-005) in browser games on a Mac, with rumble, over the Mac's built-in Bluetooth. No dongle, driver or Apple developer account.

Tested with one controller on one Apple Silicon Mac running macOS 26.7.1, in Chrome.

## Use it

You need [Node.js](https://nodejs.org) and Apple's Command Line Tools (`xcode-select --install`).

```sh
./build.sh
node server.mjs
```

1. Press the red **SYNC** button on the back of the controller, once.
2. Leave it alone for up to a minute. Its lights go out, then one comes back on. If none does, press **A**.
3. Open <http://127.0.0.1:5252/> to test the buttons and rumble.

To use it in a game you run locally, load this before the game's own code:

```html
<script src="http://127.0.0.1:5252/wiiu.js"></script>
```

The controller then appears in `navigator.getGamepads()` with the standard layout, and `vibrationActuator.playEffect('dual-rumble', …)` works. Buttons match their letters: button 0 is the one marked **A**, then **B**, **X** and **Y**. On an Xbox controller those letters sit in different places, so change `letters` in `wiiu.js` if your game cares about position instead.

## Limits

- **Keep the server running while you play.** macOS remembers the pairing, but the bridge turns on the button data and passes input and rumble to the page.
- Only pages served from `localhost` or `127.0.0.1` can use it. It does not create a system-wide gamepad, which needs an entitlement from Apple.
- It relies on private Apple calls, so a macOS update could break it.
- The motor is only on or off. Lighter rumble is made by switching it quickly.
- While the server is running, pressing **A** reconnects the controller without SYNC. In testing, one attempt dropped straight away and the next one held. If it won't come back, press SYNC again.

## How pairing works

1. After SYNC, the controller asks for a PIN: the Mac's Bluetooth address, reversed, as six raw bytes. It can't be typed, so cancel any passcode box.
2. The public `replyPINCode` turns those bytes into text first, which loses the PIN for many addresses. The bridge sends it as a number through the private `replyPINCodeWithNumber:`.
3. macOS sometimes labels the request "Just Works" (type 0) and accepts it with no PIN. The bridge catches that, inside its own process only, and sends the PIN.
4. **The controller drops the link right after pairing, then calls back by itself.** This looks like a failure but isn't. Scanning or unpairing at this point stops it from reconnecting.
5. Once it's back, macOS lists it as a HID device. The bridge waits a second, then turns off the extension encryption (`0x55` to `0xA400F0`, `0x00` to `0xA400FB`) and asks for report `0x34`. It repeats this until the controller answers.

Unpairing also takes a moment. Pairing again too soon deletes the new pairing, so the bridge waits two seconds.

## Files

- `bridge.swift`: Bluetooth, input and rumble. `./bridge --selftest` checks the PIN reply without a controller.
- `server.mjs`: shares the controller with local pages.
- `wiiu.js`: adds it to the Gamepad API.
- `test.html`: the test page.

## Credits

- [zospy/wiiu-pro-mac](https://github.com/zospy/wiiu-pro-mac) and [Demoncoeur/retro-rewind-macos-dsu](https://github.com/Demoncoeur/retro-rewind-macos-dsu), whose notes explained the drop after pairing.
- [WiiBrew](https://wiibrew.org/wiki/Wiimote) and [WiiUBrew](https://wiiubrew.org/wiki/Pro_Controller) for the protocol.

## License

[MIT](LICENSE)
