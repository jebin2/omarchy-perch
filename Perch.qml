import QtQuick
import Qt.labs.folderlistmodel
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Services.Pipewire
import Quickshell.Services.UPower
import Quickshell.Wayland
import qs.Commons

// Perch: Mochi sits on the top-right corner of the focused window.
//
// One small click-through layer window per screen; only the screen that holds
// the focused window shows her. Hyprland sends no events while a window is
// dragged or resized, so while she is awake the focused window's geometry is
// asked for a few times a second, straight from Hyprland's socket
// (`j/activewindow`, one small reply). Re-reading the whole window list would
// make every other part of the shell that watches it redo its work too.
Item {
  id: root

  property var shell: null
  property var manifest: null

  // Tunables.
  // Size, visibility, talking and the character are settings: they live in
  // ~/.config/perch/config.json (see "Settings" below) and the bar icon's
  // panel changes them.
  property real size: 0.9                   // 1.0 = a 64 x 80 px box
  readonly property int inset: 26           // gap between her and the window's right edge, px
  readonly property int sleepAfter: 90      // seconds without input before she naps
  readonly property int pollMs: 150

  property int borderSize: 2

  // Focus changes come from Quickshell; the focused window itself (geometry,
  // monitor, address) always comes from our own query, which also works
  // right after the shell starts, before Quickshell knows the active window.
  readonly property var active: Hyprland.activeToplevel
  readonly property var monitor: {
    var id = info ? Number(info.monitor) : -1
    var list = Hyprland.monitors.values
    for (var i = 0; i < list.length; i++) if (list[i].id === id) return list[i]
    return null
  }
  readonly property string monitorName: monitor ? monitor.name : ""

  // No window focused (an empty workspace): a character that can roam lives
  // on the desktop of the focused screen instead (PerchWindow sets canRoam).
  property bool canRoam: false
  readonly property bool desktop: shown && (saver || !!info && !info.address && !fallPending)
  readonly property string desktopMonitor: Hyprland.focusedMonitor ? Hyprland.focusedMonitor.name : ""
  // The bar's height on that screen (for her ladder).
  readonly property real desktopReservedTop: {
    var m = Hyprland.focusedMonitor ? Hyprland.focusedMonitor.lastIpcObject : null
    return m && m.reserved && m.reserved.length === 4 ? Number(m.reserved[1]) : 0
  }

  // The focused window, as Hyprland last reported it.
  property var info: null
  readonly property bool hasWindow: shown && !saver && !!info && !!info.at && info.at.length === 2
    && !!info.size && info.size.length === 2 && info.size[0] > 0
    && info.mapped !== false && info.hidden !== true && !(Number(info.fullscreen) >= 2)

  readonly property real winX: hasWindow ? info.at[0] - borderSize : 0
  readonly property real winY: hasWindow ? info.at[1] - borderSize : 0
  readonly property real winW: hasWindow ? info.size[0] + 2 * borderSize : 0

  // Space kept clear at the top of the focused window's screen (the bar).
  readonly property var monitorInfo: monitor ? monitor.lastIpcObject : null
  readonly property real reservedTop: monitorInfo && monitorInfo.reserved && monitorInfo.reserved.length === 4
    ? Number(monitorInfo.reserved[1]) : 0

  // (in the screensaver she's up and about at first, then sleeps)
  readonly property bool sleeping: saver ? saverTired : idle.isIdle

  // Each window arrival (focus moved to another window) makes her wave.
  // `leaving` fires just before she moves, `fell` when the window she was
  // on closed (current: the one she is on now; otherwise the one before).
  signal arrived()
  signal leaving()
  signal fell(bool current)
  // `topic` is the kind of line (a lines.json section such as "battery_low",
  // a time of day such as "morning", "app", or "say" for the IPC command)
  // and `mood` the mood it was picked from, so a character pack can react.
  signal say(string line, string topic, string mood)
  signal act(string what)
  // A message to hold up on a sign (a pack that has one shows it).
  signal showSign(string text)

  property string lastAddress: ""
  property string prevAddress: ""
  property double prevAddressAt: 0
  property bool fallPending: false

  function normAddress(a) { return String(a || "").replace(/^0x/, "").toLowerCase() }

  onActiveChanged: root.query()

  // A reply about a different window than before: she moves there.
  function noteWindow(obj) {
    var address = obj ? normAddress(obj.address) : ""
    if (address && address !== lastAddress) {
      root.leaving()
      prevAddress = lastAddress
      prevAddressAt = Date.now()
      lastAddress = address
      arrivalDelay.interval = fallPending ? 700 : 60
      arrivalDelay.restart()
    }
    root.info = obj
  }

  // Let the new window's geometry land before she reappears.
  Timer {
    id: arrivalDelay
    interval: 60
    onTriggered: { root.fallPending = false; root.arrived() }
  }

  function windowClosed(address) {
    var a = normAddress(address)
    if (!a) return
    var current = a === lastAddress
    var previous = a === prevAddress && Date.now() - prevAddressAt < 1500
    if (!current && !previous) return
    fallPending = true
    pendingLine = pickLine(lines.window_closed)
    pendingMood = pickedMood
    root.fell(current)
    arrivalDelay.interval = 700
    arrivalDelay.restart()
  }

  // ---- Character --------------------------------------------------------
  //
  // ~/.config/perch/config.json: { "character": "<name>" }. A name shipped
  // with the plugin (characters/<name>/) wins; otherwise the pack is read from
  // ~/.config/perch/characters/<name>/Character.qml, so private characters
  // never live inside the plugin folder. Switching takes effect on save.

  readonly property var builtInCharacters: ["mochi"]
  property string characterName: "mochi"
  readonly property string characterUrl: {
    var name = characterName
    if (builtInCharacters.indexOf(name) >= 0) return Qt.resolvedUrl("characters/" + name + "/Character.qml")
    return "file://" + home + "/.config/perch/characters/" + name + "/Character.qml"
  }

  // ---- Settings --------------------------------------------------------
  //
  // ~/.config/perch/config.json, all optional:
  //   { "character": "mochi", "size": 0.9, "shown": true, "talk": true }
  // plus on/off switches for each view (see `views` below).
  // Read on every save; the bar panel writes it through the `set` command.

  // What she does with windows open ("win…") and on an empty workspace
  // ("desk…"). Flying around between windows is off unless you want it.
  readonly property var views: ({
    "winSky": false, "winSenses": true, "winBreaks": true,
    "deskShow": true, "deskFly": true, "deskAir": true, "deskGames": true, "deskNotes": true, "deskSenses": true, "deskClouds": true,
    "deskSaver": false, "deskLock": false
  })
  function opt(key) { return config[key] === undefined ? views[key] : config[key] === true }
  // How she gets to the next window: "run" (jumps only to go up or down),
  // "jump", or "fly" (on her broom; also the hello loop). An old
  // `winFly: true` means "fly"; an old "walk" means "run".
  readonly property string winMove: /^(run|jump|fly)$/.test(String(config.winMove)) ? config.winMove : config.winFly === true ? "fly" : "run"
  readonly property bool winSky: opt("winSky")
  readonly property bool winSenses: opt("winSenses")
  readonly property bool winBreaks: opt("winBreaks")
  readonly property bool deskShow: opt("deskShow")
  readonly property bool deskFly: opt("deskFly")
  readonly property bool deskAir: opt("deskAir")
  readonly property bool deskGames: opt("deskGames")
  readonly property bool deskNotes: opt("deskNotes")
  readonly property bool deskSenses: opt("deskSenses")
  readonly property bool deskClouds: opt("deskClouds")
  // Screensaver: when you're away (saverAfter seconds, 150 like Omarchy's),
  // her pack's world fills the screen over everything and she lives in it;
  // after saverAwake minutes she goes to sleep there. Any input ends it.
  // Turn Omarchy's own off (idle.screensaver: 0) when you use this.
  readonly property bool deskSaver: opt("deskSaver")
  // Lock screen: Perch describes her world (and her asleep in it) in
  // $XDG_RUNTIME_DIR/perch-lockscene.json for a lock screen that draws it
  // (a lock can't show other windows; see README for the lock side).
  readonly property bool deskLock: opt("deskLock")
  readonly property int saverAfter: Number(config.saverAfter) > 0 ? Number(config.saverAfter) : 150
  readonly property real saverAwake: Number(config.saverAwake) >= 0 && config.saverAwake !== undefined ? Number(config.saverAwake) : 10
  property bool hasWorld: false        // her pack brings a world (set by PerchWindow)
  property bool saverPreview: false    // `omarchy-shell jebin2.perch screensaver`
  readonly property bool saver: deskSaver && deskShow && hasWorld && canRoam && shown && (saverIdle.isIdle || saverPreview)
  property bool saverTired: false
  onSaverChanged: if (!saver) { saverTired = false; saverPreview = false }
  Timer { interval: Math.max(1, root.saverAwake) * 60000; running: root.saver && !root.saverTired; onTriggered: root.saverTired = true }
  IdleMonitor {
    id: saverIdle
    enabled: root.deskSaver && root.hasWorld
    timeout: root.saverAfter
    respectInhibitors: true            // (a playing video keeps it off, like Omarchy's)
  }
  // Screenshots taken with the `shot` key binding: "pose" (she strikes a
  // selfie pose for it) or "hide" (she's out of the picture).
  readonly property string shots: config.shots === "hide" ? "hide" : "pose"
  // Her attitude: how often she picks a sassy line (and, in packs that
  // read buddy.sass, a sassy pose). "sweet" never, "some" now and then,
  // "lots" half the time, "diva" most of the time.
  // "loop" goes through all four in turn, 15 minutes each (by the clock, so
  // the panel can tell which one is on).
  readonly property string attitude: /^(sweet|some|lots|diva|loop)$/.test(config.attitude) ? config.attitude : "some"
  property real loopClock: Date.now()
  Timer { interval: 60000; running: root.attitude === "loop"; repeat: true; onTriggered: root.loopClock = Date.now() }
  readonly property string attitudeNow: attitude === "loop" ? ["sweet", "some", "lots", "diva"][Math.floor(loopClock / 900000) % 4] : attitude
  readonly property real sass: ({ sweet: 0, some: 0.25, lots: 0.5, diva: 0.8 })[attitudeNow]

  readonly property real minSize: 0.5
  readonly property real maxSize: 2.0
  property bool shown: true
  onShownChanged: if (shown) query()
  property var config: ({})

  FileView {
    id: configFile
    path: root.home + "/.config/perch/config.json"
    watchChanges: true
    printErrors: false
    onLoaded: root.loadConfig()
    onLoadFailed: { root.config = {}; root.applyConfig() }
    onFileChanged: reload()
  }

  function loadConfig() {
    var parsed = {}
    try { parsed = JSON.parse(configFile.text()) } catch (e) {}
    config = parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {}
    applyConfig()
  }

  function validName(v) { return typeof v === "string" && /^[A-Za-z0-9_-]{1,40}$/.test(v) }

  function applyConfig() {
    var c = config
    characterName = validName(c.character) ? c.character : "mochi"
    var z = Number(c.size)
    size = isFinite(z) && z > 0 ? Math.max(minSize, Math.min(maxSize, z)) : 0.9
    shown = c.shown !== false
    talk = c.talk !== false
  }

  function setOption(key, value) {
    var c = {}
    for (var k in config) c[k] = config[k]
    if (key === "character" && validName(value)) c.character = value
    else if (key === "size" && isFinite(Number(value))) c.size = Math.round(Math.max(minSize, Math.min(maxSize, Number(value))) * 100) / 100
    else if (key === "shots" && /^(pose|hide)$/.test(value)) c.shots = value
    else if (key === "attitude" && /^(sweet|some|lots|diva|loop)$/.test(value)) c.attitude = value
    else if (key === "winMove" && /^(run|jump|fly)$/.test(value)) { c.winMove = value; delete c.winFly }
    else if (key === "shown" || key === "talk" || views[key] !== undefined) c[key] = value === true || value === "true"
    else return
    config = c
    applyConfig()
    configFile.setText(JSON.stringify(c, null, 2) + "\n")
  }

  // ---- Talk -----------------------------------------------------------
  //
  // Lines come from lines.json next to this file; ~/.config/perch/lines.json
  // can replace any of its sections. Each entry is a list, or lists keyed by
  // mood. How often each kind may come: see alwaysTopics and the gaps below.

  property bool talk: true
  readonly property var moods: ["serious", "fun", "sassy"]
  // Four kinds of line:
  //  - always: what you asked for (`say`, a note), a closed window, a low
  //    battery, focus; it shows straight away, over whatever was up;
  //  - events (waking up, a yawn, the charger, the theme, things she
  //    senses): at least 5 s after the last line;
  //  - a different app's window ("app", on landing): at least 10 s;
  //  - chatter and the time of day: at least 45 s.
  readonly property var alwaysTopics: ["say", "window_closed", "battery_low", "focus", "sign"]
  readonly property int eventGapSec: 5
  readonly property int appGapSec: 10
  readonly property int quietGapSec: 45       // at least this long between ordinary lines
  readonly property int chatterEverySec: 360  // a random line roughly this often (+-30%)
  readonly property int breakAfterMin: 60     // break reminder after this much active time

  readonly property string home: Quickshell.env("HOME")
  readonly property string pluginDir: decodeURIComponent(String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")).replace(/\/$/, "")

  property var lines: ({})
  property double lastSaid: 0
  property string pendingLine: ""
  property string pendingMood: ""
  property bool greetPending: true
  property bool settled: false   // a few seconds after start, so startup changes stay quiet

  Timer { interval: 8000; running: true; onTriggered: root.settled = true }

  function parseLines(view) {
    try {
      var parsed = JSON.parse(view.text())
      return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {}
    } catch (e) {
      return {}
    }
  }

  function loadLines() {
    var base = parseLines(defaultLines)
    var mine = parseLines(userLines)
    var merged = Object.assign({}, base, mine)
    if (base.app && mine.app && typeof mine.app === "object") merged.app = Object.assign({}, base.app, mine.app)
    lines = merged
  }

  FileView {
    id: defaultLines
    path: root.pluginDir + "/lines.json"
    watchChanges: true
    onLoaded: root.loadLines()
    onFileChanged: reload()
  }

  FileView {
    id: userLines
    path: root.home + "/.config/perch/lines.json"
    watchChanges: true
    printErrors: false
    onLoaded: root.loadLines()
    onLoadFailed: root.loadLines()
    onFileChanged: reload()
  }

  // The mood of the line pickLine() returned last ("" for a plain list).
  property string pickedMood: ""
  function pickLine(entry) {
    var pool = [], from = []
    function add(list, mood) {
      if (!Array.isArray(list)) return
      for (var i = 0; i < list.length && i < 500; i++) {
        if (typeof list[i] === "string" && list[i].length > 0 && list[i].length <= 160) { pool.push(list[i]); from.push(mood) }
      }
    }
    if (Array.isArray(entry)) add(entry, "")
    else if (entry && typeof entry === "object") {
      for (var m = 0; m < moods.length; m++) add(entry[moods[m]], moods[m])
    }
    if (!pool.length) { pickedMood = ""; return "" }
    // The attitude setting decides sassy or not first, when there's a choice.
    var sassy = [], other = []
    for (var j = 0; j < pool.length; j++) (from[j] === "sassy" ? sassy : other).push(j)
    var pickFrom = null
    if (sassy.length && other.length) {
      if (sass === 0) pickFrom = other
      else if (sass !== 0.25) pickFrom = Math.random() < sass ? sassy : other
    }
    var k = pickFrom ? pickFrom[Math.floor(Math.random() * pickFrom.length)] : Math.floor(Math.random() * pool.length)
    pickedMood = from[k]
    return pool[k]
  }

  function speakLine(line, force, topic, mood) {
    if (!talk || !line || sleeping || !(hasWindow || desktop && canRoam) || fallPending || meeting) return false
    // Focusing: only what you asked for (say, signs, reminders) gets through.
    if (focusing && ["say", "sign", "focus"].indexOf(topic) < 0) return false
    var now = Date.now()
    var gap = alwaysTopics.indexOf(topic) >= 0 ? 0 : topic === "app" ? appGapSec : force ? eventGapSec : quietGapSec
    if (now - lastSaid < gap * 1000) return false
    lastSaid = now
    root.say(line, topic || "", mood || "")
    return true
  }

  function speak(entry, force, topic) {
    var line = pickLine(entry)
    return speakLine(line, force, topic, pickedMood)
  }

  function timeKey() {
    var h = new Date().getHours()
    return h < 2 ? "night" : h < 5 ? "latenight" : h < 11 ? "morning" : h < 14 ? "noon"
      : h < 18 ? "afternoon" : h < 22 ? "evening" : "night"
  }
  function timeEntry() { return lines.time ? lines.time[timeKey()] : null }

  function appEntry() {
    var cls = info && typeof info.class === "string" ? info.class : ""
    if (!cls || !lines.app) return null
    for (var key in lines.app) {
      if (key.length > 200) continue
      try {
        if (new RegExp(key, "i").test(cls)) return lines.app[key]
      } catch (e) {}
    }
    return null
  }

  // After she moves to a window: a line she was holding (she just fell), a
  // greeting the first time, or something about the app when it's a
  // different one than last time. (She's still on her way: PerchWindow
  // shows the line once she has landed.) A pack can have its own app lines
  // (`appLine(app, title)` in Character.qml); the hook is set by PerchWindow.
  onArrived: talkAfterArrival.restart()
  property string landedApp: ""
  property var packAppLine: null
  function appLine() {
    var cls = info && typeof info.class === "string" ? info.class : ""
    if (packAppLine) {
      try { var l = packAppLine(cls, windowTitle); if (l) return String(l) } catch (e) {}
    }
    return pickLine(appEntry())
  }
  Timer {
    id: talkAfterArrival
    interval: 450
    onTriggered: {
      var spoke = false
      if (root.pendingLine) {
        var held = root.pendingLine
        root.pendingLine = ""
        spoke = root.speakLine(held, true, "window_closed", root.pendingMood)
      } else if (root.greetPending) {
        if (root.speak(root.timeEntry(), true, root.timeKey())) { root.greetPending = false; spoke = true }
      }
      // A different app than where she last landed: a word about it (not
      // on top of a line she just said).
      var cls = root.info && typeof root.info.class === "string" ? root.info.class : ""
      if (!cls || cls === root.landedApp) return
      root.landedApp = cls
      if (!spoke) root.speakLine(root.appLine(), false, "app", "")
    }
  }

  Timer {
    id: chatter
    interval: root.chatterEverySec * 1000
    repeat: true
    running: root.talk && root.hasWindow && !root.sleeping
    onTriggered: {
      interval = root.chatterEverySec * 1000 * (0.7 + Math.random() * 0.6)
      if (Math.random() < 0.35) root.speak(root.timeEntry(), false, root.timeKey())
      else root.speak(root.lines.chatter, false, "chatter")
    }
  }

  // A yawn a few seconds before she nods off.
  IdleMonitor {
    id: drowsy
    timeout: Math.max(5, root.sleepAfter - 6)
    respectInhibitors: true
    onIsIdleChanged: {
      if (!isIdle || root.sleeping) return
      root.act("yawn")
      if (Math.random() < 0.5) root.speak(root.lines.yawn, true, "yawn")
    }
  }

  // Waking up: she stretches (Buddy does that on her own), then says hi, or
  // greets by time of day after a long nap.
  property double sleptAt: 0
  onSleepingChanged: {
    if (sleeping) { sleptAt = Date.now(); return }
    var napped = sleptAt ? Date.now() - sleptAt : 0
    if (napped > 5 * 60 * 1000) activeMinutes = 0
    var longNap = napped > 20 * 60 * 1000
    wakeTalk.entry = longNap ? timeEntry() : lines.wake
    wakeTalk.topic = longNap ? timeKey() : "wake"
    wakeTalk.restart()
    // Back after a long time away: she flies in.
    if (longNap) wantEntrance("back")
  }
  Timer {
    id: wakeTalk
    property var entry: null
    property string topic: ""
    interval: 1300
    onTriggered: root.speak(entry, true, topic)
  }

  // Break reminder after a stretch of active time.
  property int activeMinutes: 0
  Timer {
    interval: 60000
    repeat: true
    running: !root.sleeping
    onTriggered: {
      root.activeMinutes++
      if (root.activeMinutes < root.breakAfterMin || !root.talk || !root.hasWindow || !root.winBreaks || root.meeting) return
      // She stretches, then holds the reminder up (or says it).
      root.activeMinutes = 0
      root.act("stretch")
      breakSign.restart()
    }
  }

  Timer {
    id: breakSign
    interval: 2400
    onTriggered: { var l = root.pickLine(root.lines["break"]); if (l) root.showSign(l) }
  }

  // ---- Her entrance ----------------------------------------------------------
  // At login, after unlocking the screen, after the laptop wakes up, and when
  // you're back after a long time away, she comes in from off screen: on her
  // broom if her pack has one, else with a big jump. `kind`: "login",
  // "back" (unlock, long time away) or "resume".
  // It waits (up to a minute) until she can: a window or the desktop to land
  // on, not asleep, not mid-trip. Her window calls `entered()` once she's off.
  signal entrance(string kind)
  property string entrancePending: "login"
  property double entranceAt: Date.now() + 3000
  function wantEntrance(kind) { entrancePending = kind; entranceAt = Date.now() + 700 }
  function entered() { entrancePending = "" }
  Timer {
    interval: 800
    repeat: true
    running: root.entrancePending !== ""
    onTriggered: {
      var now = Date.now()
      if (now < root.entranceAt) return
      if (now - root.entranceAt > 60000) { root.entrancePending = ""; return }
      if (root.shown && (root.hasWindow || root.desktop) && !root.sleeping) root.entrance(root.entrancePending)
    }
  }
  // A suspend shows up as a gap in time: this ticks every 5 s.
  property double lastTick: Date.now()
  Timer {
    interval: 5000
    repeat: true
    running: true
    onTriggered: {
      var now = Date.now()
      if (now - root.lastTick > 60000) root.wantEntrance("resume")
      root.lastTick = now
    }
  }
  // Unlocking: Omarchy's lock screen logs "omarchy lock <time> unlocked".
  // journalctl waits on the journal (no polling) and only passes that line.
  Process {
    id: lockWatch
    command: ["journalctl", "--user", "-f", "-n", "0", "-o", "cat", "-t", "omarchy-shell", "--grep", "omarchy lock \\S+ unlocked$"]
    running: true
    stdout: SplitParser { onRead: function(line) { if (/ unlocked\s*$/.test(line)) root.wantEntrance("back") } }
    onExited: lockWatchAgain.restart()
  }
  Timer { id: lockWatchAgain; interval: 30000; onTriggered: lockWatch.running = true }

  // ---- What she notices: loud sound, mute, a too-bright screen, notifications
  // `sense(kind)`: "loud" (volume at 100% or more), "mute", "bright"
  // (brightness at max), "notify" (a notification came in; `app` is the app
  // name, never its text). Once a minute per kind (notifications: 20 s).
  signal sense(string kind, string app)
  property var lastSense: ({})
  function senseOnce(kind, app, gapMs) {
    if (!settled || !shown || meeting || focusing || sleeping) return
    if (desktop ? !deskSenses : !winSenses) return
    var now = Date.now()
    if (now - (lastSense[kind] || 0) < gapMs) return
    var o = lastSense; o[kind] = now; lastSense = o
    sense(kind, app || "")
  }

  readonly property var sink: Pipewire.defaultAudioSink
  PwObjectTracker { objects: root.sink ? [root.sink] : [] }
  readonly property real volume: sink && sink.audio ? sink.audio.volume : 0
  readonly property bool muted: !!(sink && sink.audio && sink.audio.muted)
  // She reacts on the first key press of a burst (right away), then not
  // again until the keys stop: "volup" / "voldown", "loud" at 100%.
  property real volPrev: -1           // the level before this change
  property bool volBurst: false
  onVolumeChanged: {
    var before = volPrev
    volPrev = volume
    if (!settled || before < 0 || muted || Math.abs(volume - before) < 0.003) return  // nothing on startup
    if (!volBurst) senseOnce(volume >= 0.995 ? "loud" : volume > before ? "volup" : "voldown", "", 2500)
    else if (volume >= 0.995 && before < 0.995) senseOnce("loud", "", 2500)
    volBurst = true
    volSettle.restart()
  }
  Timer { id: volSettle; interval: 900; onTriggered: root.volBurst = false }
  onMutedChanged: if (muted) senseOnce("mute", "", 2500)

  // Brightness: the first backlight in /sys (no change events there), read
  // every 0.3 s while she's up: "brighter" / "dimmer", "bright" at full,
  // on the first step of a burst like the volume.
  property string backlight: ""
  property real brightMax: 0
  property real brightLast: -1
  property bool brightBurst: false
  Process {
    command: ["sh", "-c", "for d in /sys/class/backlight/*; do [ -r \"$d/brightness\" ] && echo \"$d\" && cat \"$d/max_brightness\" && break; done"]
    running: true
    stdout: StdioCollector {
      onStreamFinished: {
        var l = text.trim().split("\n")
        if (l.length === 2 && Number(l[1]) > 0) { root.brightMax = Number(l[1]); root.backlight = l[0] }
      }
    }
  }
  FileView {
    id: brightFile
    path: root.backlight ? root.backlight + "/brightness" : ""
    printErrors: false
    onLoaded: {
      if (root.brightMax <= 0) return
      var level = Number(text()) / root.brightMax, before = root.brightLast
      root.brightLast = level
      if (before < 0 || Math.abs(level - before) < 0.001 || !root.settled) return
      if (!root.brightBurst) root.senseOnce(level >= 0.99 ? "bright" : level > before ? "brighter" : "dimmer", "", 2500)
      else if (level >= 0.99 && before < 0.99) root.senseOnce("bright", "", 2500)
      root.brightBurst = true
      brightSettle.restart()
    }
  }
  Timer { id: brightSettle; interval: 1200; onTriggered: root.brightBurst = false }
  Timer {
    interval: 300
    repeat: true
    running: root.backlight !== "" && root.shown && !root.sleeping
    onTriggered: brightFile.reload()
  }

  // Notifications: listen on the session bus for Notify calls (the app name
  // only). Not while Do Not Disturb is on.
  property bool dnd: false
  property real selfieAt: 0     // the last `selfie` / `shot` call (the shot's own notice then stays quiet)
  // Out of sight for a screenshot: back once the screenshot tool has
  // grabbed the screen (it does that as it starts).
  property bool shotHidden: false
  Timer { id: shotBack; interval: 2500; onTriggered: root.shotHidden = false }
  FileView {
    path: Quickshell.env("HOME") + "/.local/state/omarchy/notifications/quiet.json"
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: { try { root.dnd = !!JSON.parse(text()).dnd } catch (e) {} }
  }
  property int notifyArg: -1
  Process {
    id: notifyWatch
    command: ["dbus-monitor", "--session", "type='method_call',interface='org.freedesktop.Notifications',member='Notify'"]
    running: root.shown
    stdout: SplitParser {
      onRead: function(line) {
        if (line.indexOf("member=Notify") >= 0) { root.notifyArg = 0; return }
        if (root.notifyArg !== 0) return
        var m = /^\s*string "(.*)"\s*$/.exec(line)
        root.notifyArg = -1
        if (!m) return
        // Omarchy's screenshot tool announces each shot: a selfie, not a ping.
        if (/^omasnap$/i.test(m[1])) { if (Date.now() - root.selfieAt > 60000) root.senseOnce("selfie", "", 4000); return }
        if (root.dnd) return
        var app = m[1].replace(/\.desktop$/, "").replace(/^.*\./, "").replace(/[-_]+/g, " ").trim().slice(0, 24)
        if (app) root.senseOnce("notify", app.charAt(0).toUpperCase() + app.slice(1), 20000)
      }
    }
    onExited: if (root.shown) notifyRestart.restart()
  }
  Timer { id: notifyRestart; interval: 10000; onTriggered: notifyWatch.running = true }

  // ---- Sticky notes: `omarchy-shell jebin2.perch note "call mom at 6"` ---------
  // Kept in ~/.config/perch/notes.json and pinned on the desktop. A time at
  // the end ("at 6", "at 6:30pm", "at 18:30", "in 20m", "in 2h") makes her
  // hold the note up then (or as soon as you're back); then it comes down.
  readonly property string notesPath: Quickshell.env("HOME") + "/.config/perch/notes.json"
  property var notes: []
  FileView {
    id: notesStore
    path: root.notesPath
    watchChanges: true
    printErrors: false
    onFileChanged: reload()
    onLoaded: {
      try {
        var l = JSON.parse(text())
        root.notes = Array.isArray(l) ? l.filter(function(n) { return n && typeof n.text === "string" && n.text }).slice(0, 20) : []
      } catch (e) { root.notes = [] }
    }
  }
  function saveNotes(l) { notes = l; notesStore.setText(JSON.stringify(l, null, 1) + "\n") }
  function parseNote(raw) {
    var s = String(raw || "").replace(/\s+/g, " ").trim().slice(0, 140), now = new Date(), due = 0, m
    if ((m = / in (\d{1,3}) ?(m|min|mins|minutes|h|hr|hrs|hour|hours)$/i.exec(s))) {
      due = now.getTime() + Number(m[1]) * (/^h/i.test(m[2]) ? 3600000 : 60000)
      s = s.slice(0, m.index)
    } else if ((m = / (?:at|@) ?(\d{1,2})(?:[:.](\d{2}))? ?(am|pm)?$/i.exec(s))) {
      var h = Number(m[1]), mi = Number(m[2] || 0), ap = (m[3] || "").toLowerCase(), hours = []
      if (h <= 23 && mi <= 59) {
        if (ap) hours = [(h % 12) + (ap === "pm" ? 12 : 0)]
        else hours = h <= 12 ? [h % 12, h % 12 + 12] : [h]
        for (var d = 0; d < 2 && !due; d++)
          for (var i = 0; i < hours.length; i++) {
            var t = new Date(now.getFullYear(), now.getMonth(), now.getDate() + d, hours[i], mi, 0, 0).getTime()
            if (t > now.getTime() && (!due || t < due)) due = t
          }
        if (due) s = s.slice(0, m.index)
      }
    }
    return { text: s.trim(), due: due }
  }
  function addNote(raw) {
    var n = parseNote(raw)
    if (!n.text) return
    var l = notes.slice(); l.push({ id: Date.now(), text: n.text, due: n.due })
    saveNotes(l.slice(-20))
    speakLine(n.due ? "noted! \uD83D\uDCDD " + Qt.formatTime(new Date(n.due), "h:mm AP") : "noted! \uD83D\uDCDD", true, "say", "")
  }
  function removeNote(id) { saveNotes(notes.filter(function(n) { return n.id !== id })) }
  Timer {
    interval: 10000
    repeat: true
    running: root.notes.some(function(n) { return Number(n.due) > 0 })
    onTriggered: {
      if (root.sleeping || !root.shown || !(root.hasWindow || root.desktop)) return
      var now = Date.now()
      for (var i = 0; i < root.notes.length; i++) {
        var n = root.notes[i]
        if (Number(n.due) > 0 && Number(n.due) <= now) {
          root.showSign("\uD83D\uDCDD " + n.text)
          root.removeNote(n.id)
          return       // one at a time
        }
      }
    }
  }

  // ---- Focus timer: `omarchy-shell jebin2.perch focus 25` ---------------------
  // While it runs she stays put and keeps quiet; at the end she stretches and
  // holds up a break sign. The end time is kept in a file in the runtime dir
  // so the bar panel can show it and a shell restart doesn't lose it.
  readonly property string focusFile: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/perch-focus"
  property real focusEnd: 0
  property int focusMinutes: 0
  property real clock: Date.now()
  readonly property bool focusing: focusEnd > 0
  readonly property int focusLeft: focusing ? Math.max(0, Math.ceil((focusEnd - clock) / 1000)) : 0
  signal focusStarted(int minutes)
  signal focusDone(int minutes)

  function startFocus(minutes) {
    var m = Math.round(Number(minutes))
    if (!(m >= 1 && m <= 240)) m = 25
    focusMinutes = m
    clock = Date.now()
    focusEnd = clock + m * 60000
    focusStore.setText(JSON.stringify({ end: focusEnd, minutes: m }) + "\n")
    focusStarted(m)
    showSign(focusLine("focus_start").replace("{min}", m))
  }
  function stopFocus(finished) {
    if (!focusing) return
    var m = focusMinutes
    focusEnd = 0
    focusStore.setText("{}\n")
    if (!finished) return
    activeMinutes = 0          // that was the work stretch; the break comes now
    focusDone(m)
    root.act("stretch")
    focusSign.restart()
  }
  function focusLine(key) {
    var l = pickLine(lines[key])
    return l || (key === "focus_start" ? "focus · {min} min" : "break time! 🌸")
  }
  Timer {
    interval: 1000
    repeat: true
    running: root.focusing
    onTriggered: { root.clock = Date.now(); if (root.clock >= root.focusEnd) root.stopFocus(true) }
  }
  Timer {
    id: focusSign
    interval: 2400
    onTriggered: root.showSign(root.focusLine("focus_done"))
  }
  FileView {
    id: focusStore
    path: root.focusFile
    printErrors: false
    onLoaded: {
      try {
        var f = JSON.parse(text())
        if (f && Number(f.end) > Date.now()) { root.focusMinutes = Number(f.minutes) || 25; root.clock = Date.now(); root.focusEnd = Number(f.end) }
      } catch (e) {}
    }
  }

  // ---- Reminders: `omarchy reminder 30 "Pickup Jack"` ------------------------
  // Omarchy keeps a reminder's text in a file until it goes off, then deletes
  // it. A file that disappears around its due time (its name holds the
  // minutes and when it was set) has just gone off: she holds it up.
  readonly property string reminderDir: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/omarchy-reminders"
  property var reminders: ({})
  Process {
    id: reminderDirProc
    command: ["mkdir", "-p", root.reminderDir]
    running: true
    onExited: reminderFiles.folder = "file://" + root.reminderDir
  }
  FolderListModel {
    id: reminderFiles
    nameFilters: ["*.message"]
    showDirs: false
    onCountChanged: reminderRead.running = true
    onStatusChanged: if (status === FolderListModel.Ready) reminderRead.running = true
  }
  Process {
    id: reminderRead
    command: ["sh", "-c", "for f in \"$1\"/*.message; do [ -f \"$f\" ] && printf '%s\\t%s\\n' \"${f##*/}\" \"$(tr '\\n\\t' '  ' < \"$f\")\"; done", "sh", root.reminderDir]
    stdout: StdioCollector {
      onStreamFinished: {
        var now = {}, old = root.reminders
        text.split("\n").forEach(function(l) {
          var i = l.indexOf("\t")
          if (i > 0) now[l.slice(0, i)] = l.slice(i + 1).trim()
        })
        for (var name in old) {
          if (now[name] !== undefined) continue
          var m = /-(\d+)m-(\d+)\.message$/.exec(name)
          if (m && Math.abs(Date.now() / 1000 - (Number(m[2]) + Number(m[1]) * 60)) < 120 && old[name])
            root.showSign(old[name].slice(0, 80))
        }
        root.reminders = now
      }
    }
  }

  // ---- Meetings: the mic (not a level meter) or the camera in use ------------
  // She stays quiet (no lines, no songs) until it's free again. Two busy
  // checks in a row count, so a quick dictation doesn't.
  property bool meeting: false
  property int busyChecks: 0
  Process {
    id: busyProc
    command: ["sh", "-c", "m=\" $(pactl list short sources 2>/dev/null | awk '/\\.monitor/{print $1}' | tr '\\n' ' ') \"; pactl list short source-outputs 2>/dev/null | awk -v m=\"$m\" 'index(m, \" \" $2 \" \") == 0' | wc -l; fuser /dev/video* 2>/dev/null | wc -w"]
    stdout: StdioCollector {
      onStreamFinished: {
        var n = text.trim().split(/\s+/).map(Number)
        var busy = (n[0] || 0) + (n[1] || 0) > 0
        root.busyChecks = busy ? root.busyChecks + 1 : 0
        root.meeting = root.busyChecks >= 2
      }
    }
  }
  Timer { interval: 15000; repeat: true; running: true; triggeredOnStart: true; onTriggered: busyProc.running = true }

  // ---- Now playing ----------------------------------------------------------
  // A music player (not a browser or a video player): a new song goes on her
  // sign, at most every 2 minutes. A video player, or a browser on a video
  // site, is a movie: packs can grab some popcorn.
  readonly property var player: {
    var ps = Mpris.players.values
    for (var i = 0; i < ps.length; i++) if (ps[i] && ps[i].isPlaying) return ps[i]
    return null
  }
  function kindOf(p) {
    if (!p) return ""
    var id = String((p.identity || "") + " " + (p.desktopEntry || "")).toLowerCase()
    if (/mpv|vlc|celluloid|totem|haruna|kodi|jellyfin|stremio|plex|showtime/.test(id)) return "video"
    if (/firefox|chrom|brave|vivaldi|edge|zen|librewolf|opera|helium/.test(id)) return "browser"
    return "music"
  }
  readonly property string playing: kindOf(player)
  readonly property string windowTitle: info && typeof info.title === "string" ? info.title : ""
  readonly property bool music: playing === "music"
  readonly property bool movie: playing === "video"
    || playing === "browser" && /netflix|prime video|disney|hotstar|jiocinema|youtube|zee5|sonyliv|mubi|crunchyroll|hulu|max\b/i.test(windowTitle)
  readonly property string song: music && player.trackTitle
    ? "\u266a " + player.trackTitle + (player.trackArtist ? " \u2013 " + player.trackArtist : "") : ""
  property real lastSong: 0
  onSongChanged: {
    if (!song || !talk || meeting || !hasWindow || sleeping) return
    if (Date.now() - lastSong < 120000) return
    lastSong = Date.now()
    showSign(song.slice(0, 80))
  }

  // Battery and charger. This laptop's charger state can flicker, so a change
  // only counts once it has held for 5 s.
  readonly property var battery: UPower.displayDevice
  readonly property bool onBattery: UPower.onBattery
  property bool lowWarned: false
  property bool lastOnBattery: false

  function checkBattery() {
    if (!battery || !battery.isLaptopBattery) return
    var p = battery.percentage
    if (UPower.onBattery && p > 0 && p <= 0.15) {
      if (!lowWarned && speak(lines.battery_low, true, "battery_low")) lowWarned = true
    } else if (p > 0.2 || !UPower.onBattery) {
      lowWarned = false
    }
  }

  Connections {
    target: root.battery
    function onPercentageChanged() { root.checkBattery() }
  }
  Connections {
    target: UPower
    function onOnBatteryChanged() { powerSettle.restart() }
  }
  Timer {
    id: powerSettle
    interval: 5000
    onTriggered: {
      var now = UPower.onBattery
      if (now === root.lastOnBattery) return
      root.lastOnBattery = now
      if (root.settled) root.speak(now ? root.lines.unplugged : root.lines.charging, true, now ? "unplugged" : "charging")
      root.checkBattery()
    }
  }

  // A new theme means a new hoodie color.
  Connections {
    target: Color
    function onAccentChanged() { if (root.settled) themeSettle.restart() }
  }
  Timer { id: themeSettle; interval: 1500; onTriggered: root.speak(root.lines.theme, true, "theme") }

  Timer {
    interval: root.pollMs
    repeat: true
    running: !root.sleeping && root.shown
    onTriggered: root.query()
  }

  property bool queryAgain: false
  function query() {
    if (hyprSocket.connected) { queryAgain = true; return }
    hyprSocket.connected = true
  }

  Socket {
    id: hyprSocket
    property string reply: ""
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/hypr/" + Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE") + "/.socket.sock"
    parser: SplitParser {
      splitMarker: ""
      onRead: function(data) {
        if (hyprSocket.reply.length < 65536) hyprSocket.reply += data
        // Hang up as soon as the whole answer is in, before Hyprland does:
        // a peer hang-up is logged as a socket error every time.
        if (root.takeReply(hyprSocket.reply)) {
          hyprSocket.reply = ""
          hyprSocket.connected = false
        }
      }
    }
    onConnectedChanged: {
      if (connected) {
        reply = ""
        write("j/activewindow")
        flush()
        return
      }
      if (reply) root.takeReply(reply)
      reply = ""
      if (root.queryAgain) { root.queryAgain = false; Qt.callLater(root.query) }
    }
  }

  // True once `text` is a complete JSON answer; stores it.
  function takeReply(text) {
    try {
      var parsed = JSON.parse(text)
      root.noteWindow(parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : null)
      return true
    } catch (e) {
      return false
    }
  }

  Connections {
    target: Hyprland
    function onRawEvent(event) {
      var name = event ? String(event.name) : ""
      if (name === "configreloaded") { borderProc.running = true; Hyprland.refreshMonitors() }
      if (name === "monitoradded" || name === "monitorremoved") Hyprland.refreshMonitors()
      if (name === "closewindow") root.windowClosed(String(event.data || "").split(",")[0])
      if (name === "fullscreen" || name === "changefloatingmode" || name === "movewindowv2"
          || name === "openwindow" || name === "closewindow" || name === "workspacev2")
        root.query()
    }
  }

  Component.onCompleted: { Hyprland.refreshMonitors(); lastOnBattery = UPower.onBattery; query() }

  IdleMonitor {
    id: idle
    timeout: root.sleepAfter
    // A playing video holds an idle inhibitor: she stays up and watches too.
    respectInhibitors: true
  }

  // The border sits outside the window's reported geometry; she sits on it.
  Process {
    id: borderProc
    command: ["hyprctl", "getoption", "general:border_size", "-j"]
    running: true
    stdout: StdioCollector {
      onStreamFinished: {
        try {
          var value = Number(JSON.parse(text).int)
          if (value >= 0 && value <= 50) root.borderSize = value
        } catch (e) {}
      }
    }
  }

  // `omarchy-shell jebin2.perch say "text"` makes her say something;
  // `omarchy-shell jebin2.perch act wave|yawn|stretch|think|fall` plays a move;
  // other names (e.g. `act cheer`) go to the character pack.
  ShellIpc {
    target: "jebin2.perch"

    function say(text: string): void {
      var line = String(text || "").trim().slice(0, 160)
      if (line) root.speakLine(line, true, "say", "")
    }

    // `omarchy-shell jebin2.perch sign "text"`: she holds the text up on a
    // sign if her pack has one, otherwise she says it.
    function sign(text: string): void {
      var line = String(text || "").trim().slice(0, 80)
      if (!line) return
      root.showSign(line)
    }

    // `selfie`: she strikes a selfie pose now. Bind your screenshot key to
    // `omarchy-shell -q jebin2.perch selfie; sleep 0.8; omarchy-capture-screenshot`
    // and she's in the shot.
    function selfie(): void { root.selfieAt = Date.now(); root.senseOnce("selfie", "", 0) }
    // `shot`: get ready for a screenshot as set in the panel (pose, or step
    // out of the picture) and print how long to wait before taking it, in
    // seconds. For a screenshot key:
    //   d=$(omarchy-shell jebin2.perch shot); sleep "${d:-0}"; omarchy-capture-screenshot
    function shot(): string {
      if (!root.shown) return "0"
      root.selfieAt = Date.now()
      if (root.shots === "hide") { root.shotHidden = true; shotBack.restart(); return "0.15" }
      root.senseOnce("selfie", "", 0)
      return "0.8"
    }

    // `note "call mom at 6"` pins a sticky note (a time at the end is
    // optional); `notes` lists them; `unnote 2` / `unnote all` takes down.
    function note(text: string): void { root.addNote(text) }
    function notes(): string {
      return root.notes.map(function(n, i) {
        return (i + 1) + ". " + n.text + (Number(n.due) > 0 ? "  (" + Qt.formatDateTime(new Date(Number(n.due)), "ddd h:mm AP") + ")" : "")
      }).join("\n") || "no notes"
    }
    function unnote(which: string): void {
      if (which === "all") { root.saveNotes([]); return }
      var i = Number(which) - 1
      if (i >= 0 && i < root.notes.length) root.removeNote(root.notes[i].id)
    }

    // `focus 25` starts a focus timer (minutes); `focus 0` stops it.
    function focus(minutes: string): void {
      var m = Number(minutes)
      if (m > 0) root.startFocus(m)
      else root.stopFocus(false)
    }

    function act(what: string): void {
      var move = String(what || "")
      if (move === "fall") { root.fallPending = true; root.fell(true); arrivalDelay.interval = 700; arrivalDelay.restart() }
      else if (/^[a-z][a-z0-9_-]{0,31}$/.test(move)) root.act(move)
    }

    // character <name> | size <0.5..2.0> | shown true/false | talk true/false
    // | shots pose/hide | attitude sweet/some/lots/diva/loop
    // | winMove run/jump/fly | winSky, winSenses, winBreaks, deskShow, deskFly, deskAir, deskGames,
    //   deskNotes, deskSenses, deskClouds, deskSaver, deskLock true/false
    function set(key: string, value: string): void {
      root.setOption(String(key || ""), String(value || ""))
    }

    function toggle(): void { root.setOption("shown", root.shown ? "false" : "true") }

    // `omarchy-shell jebin2.perch screensaver`: preview the screensaver now
    // (needs it on and a pack with a world); any key, click or move ends it.
    function screensaver(): void { root.saverPreview = !root.saverPreview }
  }

  Variants {
    model: Quickshell.screens

    delegate: Component {
      PerchWindow {
        required property var modelData
        screen: modelData
        perch: root
      }
    }
  }
}
