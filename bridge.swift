// Pairs a Wii U Pro Controller (WUP-005), then prints its state and plays rumble.
// stdout: "S <status>" and "P <buttons> <lx> <ly> <rx> <ry>"; stdin: "r <ms> <strength>".
import Foundation
import IOBluetooth
import IOKit.hid

func say(_ line: String) { print(line); fflush(stdout) }
func status(_ text: String) { say("S " + text) }
func isPad(_ name: String?) -> Bool { name?.hasPrefix("Nintendo RVL-CNT-01-UC") ?? false }
func hex(_ code: IOReturn) -> String { String(format: "0x%08x", UInt32(bitPattern: code)) }

final class Bridge: NSObject, IOBluetoothDeviceInquiryDelegate, IOBluetoothDevicePairDelegate {
  var inquiry: IOBluetoothDeviceInquiry?
  var pair: IOBluetoothDevicePair?
  var device: IOBluetoothDevice?
  var hid: IOHIDDevice?
  var hidManager: IOHIDManager?
  let hidBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
  var reports = Set<UInt8>()
  var attempts = 0
  var seen = Set<String>()
  var live = false
  var finished: IOBluetoothDevicePair?
  var pairedAt = Date.distantPast
  var link = 0, answered = false
  var motor = false
  var strength = 0.0, until = Date.distantPast, debt = 0.0
  var centre: [Double]?
  var last = ""

  func start() {
    interceptPairing()
    watchHID()
    Timer.scheduledTimer(withTimeInterval: 0.015, repeats: true) { _ in self.tickMotor() }
    search()
  }

  var paired: Bool {
    (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []).contains { isPad($0.name) }
  }

  // A paired controller calls the Mac back by itself, first just after pairing
  // and later on any button. Scanning gets in the way, so stay quiet, then scan
  // briefly in case SYNC was pressed instead.
  func search() {
    guard hid == nil, pair == nil else { return }
    guard paired || Date().timeIntervalSince(pairedAt) < 60 else { return scan() }
    status("Paired. Waiting for the controller to call back. Press A if its lights are off.")
    let now = link
    DispatchQueue.main.asyncAfter(deadline: .now() + (Date().timeIntervalSince(pairedAt) < 60 ? 60 : 20)) {
      guard now == self.link, self.hid == nil, self.pair == nil, self.device == nil else { return }
      self.scan()
    }
  }

  func scan() {
    guard hid == nil, pair == nil else { return }
    inquiry = IOBluetoothDeviceInquiry(delegate: self)
    inquiry?.inquiryLength = 8
    inquiry?.updateNewDeviceNames = true
    let result = inquiry?.start() ?? kIOReturnError
    status(result == kIOReturnSuccess ? "Searching. Press the red SYNC button on the back." : "Search failed \(hex(result))")
  }

  func deviceInquiryDeviceFound(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!) { found(device) }
  func deviceInquiryDeviceNameUpdated(_ sender: IOBluetoothDeviceInquiry!, device: IOBluetoothDevice!, devicesRemaining: UInt32) { found(device) }
  func deviceInquiryComplete(_ sender: IOBluetoothDeviceInquiry!, error: IOReturn, aborted: Bool) {
    guard device == nil else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if self.device == nil { self.search() } }
  }

  func found(_ candidate: IOBluetoothDevice) {
    guard device == nil else { return }
    let kind = candidate.classOfDevice, name = candidate.name ?? ""
    let key = candidate.addressString ?? ""
    if seen.insert(key + name).inserted {
      status(String(format: "Saw a device: class 0x%06x, %@", kind, isPad(name) ? "the controller" : name.isEmpty ? "no name yet" : name.contains(where: { $0 == "-" || $0 == ":" }) && name.count == 17 ? "address only" : "something else"))
    }
    if isPad(name) { return begin(candidate) }
    // 0x002508 is this controller's class. Until macOS learns the name it shows
    // none, or the address. Only a different real name rules the device out.
    guard kind == 0x002508 else { return }
    let plain = { (text: String) in text.lowercased().filter { $0.isLetter || $0.isNumber } }
    guard name.isEmpty || plain(name) == plain(key) else { return }
    status("Treating the unnamed gamepad as the controller.")
    begin(candidate)
  }

  func begin(_ candidate: IOBluetoothDevice) {
    guard device == nil else { return }
    if candidate.isPaired(), Date().timeIntervalSince(pairedAt) < 90 { return }
    device = candidate
    inquiry?.stop()
    // Being discoverable means SYNC was pressed, which can make the controller
    // forget this Mac. Drop the Mac's half too, so they pair afresh.
    let remove = NSSelectorFromString("remove")
    if candidate.isPaired(), candidate.responds(to: remove) {
      status("Clearing the old pairing.")
      _ = candidate.perform(remove)
      // macOS unpairs in the background. Pairing too soon loses the new pairing.
      DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.startPairing(candidate) }
      return
    }
    startPairing(candidate)
  }

  func startPairing(_ candidate: IOBluetoothDevice) {
    status("Found the controller. Pairing.")
    pair = IOBluetoothDevicePair(device: candidate)
    pair?.delegate = self
    // Ask macOS to leave the PIN to this tool instead of showing its own box.
    let own = NSSelectorFromString("setUserDefinedPincode:")
    if let pair, pair.responds(to: own) { pair.setValue(true, forKey: "userDefinedPincode") }
    let result = pair?.start() ?? kIOReturnError
    if result != kIOReturnSuccess { retryPairing("Pairing did not start \(hex(result))") }
  }

  func retryPairing(_ why: String) {
    guard pair != nil else { return }
    status(why + ". Press SYNC again to retry.")
    pair = nil
    device = nil
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.search() }
  }

  // The SYNC button expects this Mac's Bluetooth address, reversed, as the PIN.
  func devicePairingPINCodeRequest(_ sender: Any!) {
    status("Replying with the PIN.")
    let bytes = (IOBluetoothHostController.default().addressAsString() ?? "")
      .split(whereSeparator: { $0 == "-" || $0 == ":" }).compactMap { UInt8($0, radix: 16) }
    guard bytes.count == 6 else { return status("Could not read this Mac's Bluetooth address") }
    // replyPINCode() turns these bytes into text first, which loses any address
    // that isn't valid UTF-8. Pack them as macOS does and send the number.
    let number = bytes.reduce(Int64(0)) { $0 << 8 | Int64($1) }
    let send = NSSelectorFromString("replyPINCodeWithNumber:")
    guard let pair, pair.responds(to: send) else { return status("This macOS version can't send a numeric PIN") }
    _ = pair.perform(send, with: NSNumber(value: number))
  }

  // macOS 26 labels this controller's request "Just Works" (type 0) and accepts
  // it with no PIN, so the controller times out. Answer with the PIN instead.
  // This replaces the handler in this process only.
  func interceptPairing() {
    let selector = NSSelectorFromString("pairingAgent:peerDidRequestPairing:type:passkey:")
    guard let kind = NSClassFromString("IOBluetoothCoreBluetoothCoordinator"),
      let method = class_getInstanceMethod(kind, selector)
    else { return status("This macOS version has no pairing handler to intercept") }
    typealias Handler = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, Int, AnyObject?) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Handler.self)
    let block: @convention(block) (AnyObject, AnyObject?, AnyObject?, Int, AnyObject?) -> Void = { me, agent, peer, type, key in
      DispatchQueue.main.async {
        status("macOS asked for pairing type \(type)")
        guard type == 0, let pair = self.pair else { return original(me, selector, agent, peer, type, key) }
        self.attempts += 1
        let reply = self.attempts % 2 == 1 ? 6 : 0
        pair.setValue(reply, forKey: "currentPairingType")
        status("Sending the PIN as type \(reply)")
        self.devicePairingPINCodeRequest(pair)
      }
    }
    method_setImplementation(method, imp_implementationWithBlock(block))
  }

  func devicePairingFinished(_ sender: Any!, error: IOReturn) {
    guard error == kIOReturnSuccess else { return retryPairing("Pairing failed \(hex(error))") }
    // It also reports a later disconnect as a failure, so stop listening. Keep
    // it alive while macOS finishes connecting.
    pair?.delegate = nil
    finished = pair
    pair = nil
    device = nil
    pairedAt = Date()
    status("Paired.")
    if hid == nil { search() }
  }

  // Once paired, macOS connects the controller itself and lists it as a HID device.
  func watchHID() {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    hidManager = manager
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x057e, kIOHIDProductIDKey: 0x0330] as CFDictionary)
    let me = Unmanaged.passUnretained(self).toOpaque()
    IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, dev in
      Unmanaged<Bridge>.fromOpaque(ctx!).takeUnretainedValue().claimed(dev)
    }, me)
    IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, _ in
      let bridge = Unmanaged<Bridge>.fromOpaque(ctx!).takeUnretainedValue()
      bridge.hid = nil
      bridge.lost()
    }, me)
    IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    let result = IOHIDManagerOpen(manager, 0)
    if result != kIOReturnSuccess { status("HID watch failed \(hex(result))") }
  }

  func claimed(_ dev: IOHIDDevice) {
    hid = dev
    inquiry?.stop()
    let me = Unmanaged.passUnretained(self).toOpaque()
    IOHIDDeviceRegisterInputReportCallback(dev, hidBuffer, 64, { ctx, _, _, _, id, data, count in
      var bytes = [UInt8](UnsafeBufferPointer(start: data, count: count))
      if bytes.first != UInt8(truncatingIfNeeded: id) { bytes.insert(UInt8(truncatingIfNeeded: id), at: 0) }
      Unmanaged<Bridge>.fromOpaque(ctx!).takeUnretainedValue().report(bytes)
    }, me)
    setUp()
  }

  func setUp() {
    link += 1
    live = true
    answered = false
    centre = nil
    reports = []
    status("Connected. Starting it up.")
    // macOS is still configuring the link, and rejects writes for a moment.
    configure(link, after: 1, tries: 6)
  }

  // Turn on unencrypted extension data, then stream it. Repeat until it answers.
  func configure(_ now: Int, after delay: Double, tries: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      guard now == self.link, self.live, !self.answered else { return }
      guard tries > 0 else { return status("Connected, but it isn't answering.") }
      let steps: [[UInt8]] = [[0x11, 0x10], self.poke(0xf0, 0x55), self.poke(0xfb, 0x00), [0x12, 0x00, 0x34]]
      for (n, step) in steps.enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(n)) { if now == self.link { self.write(step) } }
      }
      self.configure(now, after: 2.5, tries: tries - 1)
    }
  }

  func poke(_ register: UInt8, _ value: UInt8) -> [UInt8] {
    [0x16, 0x04, 0xa4, 0x00, register, 1, value] + [UInt8](repeating: 0, count: 15)
  }

  func lost() {
    link += 1
    live = false
    motor = false
    until = .distantPast
    last = ""
    status("Link closed.")
    device = nil
    search()
  }

  // Every output report carries the motor state in its first payload bit.
  func write(_ bytes: [UInt8]) {
    guard live else { return }
    var out = bytes
    if motor { out[1] |= 1 }
    guard let hid else { return }
    let result = IOHIDDeviceSetReport(hid, kIOHIDReportTypeOutput, CFIndex(out[0]), out, out.count)
    if result != kIOReturnSuccess { status(String(format: "Write failed for 0x%02x: ", out[0]) + hex(result)) }
  }

  func report(_ r: [UInt8]) {
    guard let id = r.first else { return }
    if reports.insert(id).inserted { status(String(format: "First report 0x%02x, %d bytes", id, r.count)) }
    // A status report stops the stream until the mode is set again.
    if id == 0x20 { return write([0x12, 0x00, 0x34]) }
    guard id == 0x34, r.count >= 14 else { return }
    let e = Array(r[3...])
    // LX, RX, LY, RY.
    let raw = [0, 2, 4, 6].map { Double(UInt16(e[$0]) | UInt16(e[$0 + 1] & 0x0f) << 8) }
    guard raw.contains(where: { $0 > 0 }) else { return }
    answered = true
    if centre == nil { centre = raw.map { abs($0 - 2048) < 300 ? $0 : 2048 } }
    let v = zip(raw, centre!).map { max(-1, min(1, ($0 - $1) / 1050)) }
    let down = { (byte: Int, bit: UInt8) in e[byte] >> bit & 1 == 0 }
    // Standard gamepad order, by position: B, A, Y, X, L, R, ZL, ZR, -, +, sticks, d-pad, Home.
    let order: [(Int, UInt8)] = [(9, 6), (9, 4), (9, 5), (9, 3), (8, 5), (8, 1), (9, 7), (9, 2), (8, 4), (8, 2),
      (10, 1), (10, 0), (9, 0), (8, 6), (9, 1), (8, 7), (8, 3)]
    var buttons = 0
    for (n, b) in order.enumerated() where down(b.0, b.1) { buttons |= 1 << n }
    let line = "P \(buttons) " + [v[0], -v[2], v[1], -v[3]].map { String(format: "%.2f", $0) }.joined(separator: " ")
    guard line != last else { return }
    last = line
    say(line)
  }

  // The motor only turns on or off, so switch it quickly for lighter pulses.
  func tickMotor() {
    guard live, answered else { return }
    var on = false
    if Date() < until {
      debt += strength
      if debt >= 1 { debt -= 1; on = true }
    }
    guard on != motor else { return }
    motor = on
    write([0x10, 0])
  }

  func command(_ line: String) {
    let parts = line.split(separator: " ").compactMap { Double($0) }
    guard line.hasPrefix("r"), parts.count == 2 else { return }
    strength = min(1, max(0, parts[1]))
    until = strength > 0 ? Date().addingTimeInterval(min(2000, parts[0]) / 1000) : .distantPast
    debt = 1 - strength
  }
}

let bridge = Bridge()
if CommandLine.arguments.contains("--selftest") {
  // Run the PIN reply against a device that doesn't exist.
  bridge.interceptPairing()
  bridge.device = IOBluetoothDevice(addressString: "02-00-00-00-00-01")
  bridge.pair = IOBluetoothDevicePair(device: bridge.device)
  let kind: AnyObject = NSClassFromString("IOBluetoothCoreBluetoothCoordinator")!
  let shared = kind.perform(NSSelectorFromString("sharedInstance")).takeUnretainedValue()
  let selector = NSSelectorFromString("pairingAgent:peerDidRequestPairing:type:passkey:")
  typealias Handler = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?, Int, AnyObject?) -> Void
  let handler = unsafeBitCast(class_getMethodImplementation(type(of: shared), selector), to: Handler.self)
  handler(shared, selector, nil, nil, 0, nil)
  handler(shared, selector, nil, nil, 0, nil)
  DispatchQueue.main.asyncAfter(deadline: .now() + 1) { status("Self-test finished"); exit(0) }
  RunLoop.main.run()
}
bridge.start()
DispatchQueue.global().async {
  while let line = readLine() { DispatchQueue.main.async { bridge.command(line) } }
  exit(0)
}
RunLoop.main.run()
