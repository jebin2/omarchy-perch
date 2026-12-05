import QtQuick
import Quickshell
import Quickshell.Io
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// Perch's bar icon. Click for a small card: pick her character, show or
// hide her, let her talk or not, her size, the screensaver and lock screen
// switches (packs with a world), and buttons to make her do things or start
// a focus timer. Right-click hides or shows her.
//
// The panel only reads ~/.config/perch/config.json; every change goes to the
// Perch service with `omarchy-shell jebin2.perch set …`, which writes it.
Panel {
  id: root
  moduleName: "jebin2.perch"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  readonly property string home: Quickshell.env("HOME")
  readonly property var builtIn: ["mochi"]

  // Settings as saved (the service fills in the same defaults).
  property var config: ({})
  readonly property string character: validName(config.character) ? config.character : "mochi"
  readonly property real size: isFinite(Number(config.size)) && Number(config.size) > 0 ? Number(config.size) : 0.9
  readonly property bool shown: config.shown !== false
  readonly property bool talk: config.talk !== false

  // The two switches the panel keeps (everything else keeps its value in
  // config.json and can still be set with `omarchy-shell jebin2.perch set`).
  function opt(key) { return config[key] === true }

  // Moves her character adds (the service writes them when it loads her).
  property var packMoves: []
  property bool packFlies: false
  property bool packWorld: false
  FileView {
    path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/perch-moves.json"
    watchChanges: true
    printErrors: false
    onLoaded: {
      try {
        var o = JSON.parse(text())
        root.packMoves = Array.isArray(o.moves) ? o.moves : []
        root.packFlies = o.flies === true
        root.packWorld = o.world === true
      } catch (e) { root.packMoves = []; root.packFlies = false; root.packWorld = false }
    }
    onLoadFailed: { root.packMoves = []; root.packFlies = false; root.packWorld = false }
    onFileChanged: reload()
  }
  readonly property var moves: {
    var l = ["wave", "think", "yawn", "stretch", "fall"].map(function(m) { return { id: m, label: strings.t("move." + m) } })
    if (packFlies) l.push({ id: "fly", label: strings.t("move.fly") })
    for (var i = 0; i < packMoves.length; i++) {
      var m = packMoves[i]
      if (m && /^[a-z][a-z0-9_-]{0,31}$/.test(String(m.id)) && !l.some(function(x) { return x.id === m.id }))
        l.push({ id: String(m.id), label: String(m.label || m.id).slice(0, 24) })
    }
    return l
  }
  function shell(args) { Quickshell.execDetached(["omarchy-shell", "jebin2.perch"].concat(args)) }

  // Built-in packs, then the user's own from ~/.config/perch/characters.
  property var userPacks: []
  readonly property var characters: {
    var list = builtIn.slice()
    for (var i = 0; i < userPacks.length; i++) if (list.indexOf(userPacks[i]) < 0) list.push(userPacks[i])
    if (list.indexOf(character) < 0) list.push(character)
    return list
  }

  function validName(v) { return typeof v === "string" && /^[A-Za-z0-9_-]{1,40}$/.test(v) }

  // "my-cat_pack" -> "My cat pack"
  function label(name) {
    var s = String(name).replace(/[-_]+/g, " ")
    return s.charAt(0).toUpperCase() + s.slice(1)
  }

  function set(key, value) {
    Quickshell.execDetached(["omarchy-shell", "jebin2.perch", "set", key, String(value)])
  }
  // Focus timer: the service keeps its end time in this file.
  property real focusEnd: 0
  property real clock: Date.now()
  readonly property int focusLeft: focusEnd > clock ? Math.ceil((focusEnd - clock) / 1000) : 0
  function runFocus(minutes) {
    Quickshell.execDetached(["omarchy-shell", "jebin2.perch", "focus", String(minutes)])
  }
  FileView {
    path: (Quickshell.env("XDG_RUNTIME_DIR") || "/tmp") + "/perch-focus"
    watchChanges: true
    printErrors: false
    onLoaded: { try { root.focusEnd = Number(JSON.parse(text()).end) || 0 } catch (e) { root.focusEnd = 0 }; root.clock = Date.now() }
    onLoadFailed: root.focusEnd = 0
    onFileChanged: reload()
  }
  Timer {
    interval: 1000
    repeat: true
    running: root.opened && root.focusEnd > 0
    onTriggered: root.clock = Date.now()
  }

  function act(move) {
    Quickshell.execDetached(["omarchy-shell", "jebin2.perch", "act", move])
  }

  FileView {
    id: configFile
    path: root.home + "/.config/perch/config.json"
    watchChanges: true
    printErrors: false
    onLoaded: {
      var c = {}
      try { c = JSON.parse(text()) } catch (e) {}
      root.config = c && typeof c === "object" && !Array.isArray(c) ? c : {}
    }
    onLoadFailed: root.config = {}
    onFileChanged: reload()
  }

  // List the user's packs: folders holding a Character.qml.
  Process {
    id: scan
    command: ["find", root.home + "/.config/perch/characters", "-mindepth", "2", "-maxdepth", "2", "-name", "Character.qml"]
    stdout: StdioCollector {
      onStreamFinished: {
        var names = []
        var lines = text.split("\n")
        for (var i = 0; i < lines.length && names.length < 50; i++) {
          var parts = lines[i].split("/")
          var name = parts.length >= 2 ? parts[parts.length - 2] : ""
          if (root.validName(name) && names.indexOf(name) < 0) names.push(name)
        }
        names.sort()
        root.userPacks = names
      }
    }
  }

  Component.onCompleted: scan.running = true
  onOpenedChanged: { if (opened && !scan.running) scan.running = true; if (!opened) allMoves = false }
  property bool allMoves: false   // the move grid shows all of them

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: ""
    opacity: root.shown ? 1.0 : 0.45
    onPressed: function(b) {
      if (b === Qt.RightButton) root.set("shown", !root.shown)
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(340))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(620))

    content: PanelKeyCatcher {
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }

      // Scrolls when the screen is too short for all of it.
      Flickable {
        anchors.fill: parent
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

      Column {
        id: column
        width: parent.width
        spacing: Style.space(12)

        PanelHero {
          width: parent.width
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          title: strings.t("title")
          meta: root.shown ? root.label(root.character) : strings.t("status.hidden")
          iconComponent: Text {
            textFormat: Text.PlainText
            text: ""
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.display
          }
        }

        Dropdown {
          width: parent.width
          label: strings.t("character")
          fontFamily: root.bar.fontFamily
          options: root.characters.map(function(n) { return { value: n, label: root.label(n) } })
          value: root.character
          onChanged: function(v) { root.set("character", v) }
        }

        Pair {
          width: parent.width; foreground: root.bar.foreground; fontFamily: root.bar.fontFamily
          leftLabel: strings.t("show.short"); leftOn: root.shown
          rightLabel: strings.t("talk.label"); rightOn: root.talk; rightEnabled: root.shown
          onLeftClicked: root.set("shown", !root.shown)
          onRightClicked: root.set("talk", !root.talk)
        }

        Column {
          width: parent.width
          spacing: Style.space(6)
          Text {
            textFormat: Text.PlainText
            text: strings.t("size").arg(Math.round(sizeSlider.liveValue * 100))
            color: Qt.darker(root.bar.foreground, 1.4)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }
          PanelSlider {
            id: sizeSlider
            width: parent.width
            bar: root.bar
            minimum: 0.5
            maximum: 2.0
            step: 0.05
            value: root.size
            onReleased: function(v) { root.set("size", v.toFixed(2)) }
          }
        }

        // Her world as the screensaver and on the lock screen (packs with a world).
        Pair {
          width: parent.width; foreground: root.bar.foreground; fontFamily: root.bar.fontFamily
          visible: root.packWorld
          leftLabel: strings.t("opt.deskSaver"); leftOn: root.opt("deskSaver"); leftEnabled: root.shown
          rightLabel: strings.t("opt.deskLock"); rightOn: root.opt("deskLock"); rightEnabled: root.shown
          onLeftClicked: root.set("deskSaver", !root.opt("deskSaver"))
          onRightClicked: root.set("deskLock", !root.opt("deskLock"))
        }

        PanelSectionHeader {
          width: parent.width
          text: root.focusLeft > 0
            ? strings.t("focus.left").arg(Math.floor(root.focusLeft / 60) + ":" + ("0" + root.focusLeft % 60).slice(-2))
            : strings.t("moves")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        // Things to make her do, three to a row; then the focus timer.
        Grid {
          id: actions
          width: parent.width
          columns: 3
          spacing: Style.space(6)
          readonly property real cell: (width - 2 * spacing) / 3
          Repeater {
            // (the first 8, then More… for the rest)
            model: (root.allMoves || root.moves.length <= 9 ? root.moves
                : root.moves.slice(0, 8).concat([{ id: "more", label: strings.t("moves.more").arg(root.moves.length - 8) }]))
              .concat(root.allMoves && root.moves.length > 9 ? [{ id: "less", label: strings.t("moves.less") }] : [])
              .concat(root.focusLeft > 0
              ? [{ id: "focus:0", label: strings.t("focus.stop") }]
              : [{ id: "focus:25", label: strings.t("focus.short").arg(25) }, { id: "focus:50", label: strings.t("focus.short").arg(50) }])
            delegate: Button {
              required property var modelData
              width: actions.cell
              text: modelData.label
              enabled: root.shown
              opacity: enabled ? 1.0 : 0.5
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              bordered: true
              onClicked: {
                var id = String(modelData.id)
                if (id === "more" || id === "less") root.allMoves = id === "more"
                else if (id.indexOf("focus:") === 0) root.runFocus(Number(id.slice(6)))
                else root.act(id)
              }
            }
          }
        }
      }
      }
    }
  }
}
