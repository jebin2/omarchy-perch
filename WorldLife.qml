import QtQuick

// A pack world's life, drawn over its picture: the pack lists it in
// world.life, everything in the picture's own pixels (see CHARACTERS.md).
// Textures come from the pack ("image": Qt.resolvedUrl(...)).
//   {"type": "mist", "y", "h", "speed" (px/s, - drifts left), "opacity", "image"}  (image: seamless, 4:1)
//   {"type": "glow", "x", "y", "r", "image", "flicker": "fire" | "lantern"}
//   {"type": "sparks", "x", "y", "rise", "count"}
//   {"type": "ripples", "x": [x0, x1], "y": [y0, y1], "r", "every" (s)}
//   {"type": "sway", "image" (that part, cut out), "x", "y", "w", "h", "px", "py" (pivot), "angle" (deg), "period" (s)}
//   {"type": "drops", "image", "size", "from": [[x, y]...], "land": [y0, y1], "every": [s0, s1]}
// Nothing moves while `running` is false (she isn't in the world).
Item {
  id: life

  property var def: null
  property real k: 1
  property real x0: 0
  property real y0: 0
  property bool running: false

  function wx(x) { return x0 + x * k }
  function wy(y) { return y0 + y * k }
  function pick(a, b) { return a + Math.random() * (b - a) }
  function list(type) {
    var all = def && def.life ? def.life : [], out = []
    for (var i = 0; i < all.length; i++) if (all[i].type === type) out.push(all[i])
    return out
  }
  function src(e) { return e.image || "" }

  // ---- Sway: a part of the picture (a tree's crown) rocking on a pivot --------
  Repeater {
    model: life.list("sway")
    Image {
      id: sway
      required property var modelData
      readonly property real per: Number(modelData.period || 5) * 1000
      x: life.wx(Number(modelData.x)); y: life.wy(Number(modelData.y))
      width: Number(modelData.w) * life.k; height: Number(modelData.h) * life.k
      source: life.src(modelData)
      smooth: true
      asynchronous: true
      property real t: 0
      NumberAnimation on t { running: life.running; from: 0; to: 2 * Math.PI; duration: sway.per * 3; loops: Animation.Infinite }
      // Two slow waves: a breeze that comes and goes.
      transform: Rotation {
        origin.x: (Number(sway.modelData.px) - Number(sway.modelData.x)) * life.k
        origin.y: (Number(sway.modelData.py) - Number(sway.modelData.y)) * life.k
        angle: Number(sway.modelData.angle || 0.6) * (0.7 * Math.sin(3 * sway.t) + 0.3 * Math.sin(2 * sway.t + 1)) * (0.75 + 0.25 * Math.sin(sway.t))
      }
    }
  }

  // ---- Mist: a seamless band, drifting --------------------------------------
  Repeater {
    model: life.list("mist")
    Item {
      id: mist
      required property var modelData
      readonly property real tw: 1024 / 256 * height
      x: 0; width: life.width
      y: life.wy(Number(modelData.y)); height: Number(modelData.h) * life.k
      clip: true
      opacity: Number(modelData.opacity || 0.3)
      property real shift: 0
      NumberAnimation on shift {
        running: life.running
        from: 0; to: mist.tw
        duration: Math.max(1000, mist.tw / (Math.abs(Number(mist.modelData.speed) || 20) * life.k) * 1000)
        loops: Animation.Infinite
      }
      Row {
        x: Number(mist.modelData.speed) < 0 ? -mist.shift : mist.shift - mist.tw
        Repeater {
          model: Math.ceil(life.width / Math.max(1, mist.tw)) + 2
          Image {
            width: mist.tw; height: mist.height
            source: life.src(mist.modelData)
            smooth: true
            asynchronous: true
          }
        }
      }
    }
  }

  // ---- Glows: fire and lantern light, flickering ----------------------------
  Repeater {
    model: life.list("glow")
    Image {
      id: glow
      required property var modelData
      readonly property bool fire: modelData.flicker === "fire"
      readonly property real r: Number(modelData.r || 60) * life.k
      width: 2 * r; height: 2 * r
      x: life.wx(Number(modelData.x)) - r
      y: life.wy(Number(modelData.y)) - r
      source: life.src(modelData)
      smooth: true
      asynchronous: true
      opacity: fire ? 0.7 : 0.6
      Behavior on opacity { NumberAnimation { duration: glow.fire ? 110 : 600; easing.type: Easing.InOutSine } }
      Behavior on scale { NumberAnimation { duration: glow.fire ? 140 : 700; easing.type: Easing.InOutSine } }
      Timer {
        running: life.running
        repeat: true
        interval: glow.fire ? 120 : 700
        onTriggered: {
          interval = glow.fire ? life.pick(80, 200) : life.pick(500, 1400)
          glow.opacity = glow.fire ? life.pick(0.5, 0.9) : life.pick(0.48, 0.68)
          glow.scale = glow.fire ? life.pick(0.9, 1.1) : life.pick(0.96, 1.03)
        }
      }
    }
  }

  // ---- Sparks: rising off a fire --------------------------------------------
  Repeater {
    model: life.list("sparks")
    Item {
      id: sp
      required property var modelData
      x: life.wx(Number(modelData.x)); y: life.wy(Number(modelData.y))
      Repeater {
        model: Number(sp.modelData.count || 7)
        Rectangle {
          id: spark
          required property int index
          readonly property real seed: (index * 0.618) % 1
          property real t: seed
          NumberAnimation on t {
            running: life.running
            from: 0; to: 1
            duration: 1500 + 1300 * spark.seed
            loops: Animation.Infinite
          }
          width: Math.max(1.5, 2.4 * life.k); height: width; radius: width / 2
          color: spark.seed > 0.5 ? "#ffcf6a" : "#ff9a3c"
          x: (spark.seed - 0.5) * 22 * life.k + Math.sin(t * 7 + index) * 6 * life.k * t
          y: -t * Number(sp.modelData.rise || 90) * life.k
          opacity: t < 0.1 ? t * 10 : (1 - t) * 0.95
        }
      }
    }
  }

  // ---- Ripples: rings on the water now and then ------------------------------
  Repeater {
    model: life.list("ripples")
    Item {
      id: pond
      required property var modelData
      Repeater {
        model: 3
        Rectangle {
          id: ring
          required property int index
          property real t: 1
          property real cx: 0
          property real cy: 0
          readonly property real r: Number(pond.modelData.r || 22) * life.k * (0.15 + t)
          x: cx - r; y: cy - r * 0.28
          width: 2 * r; height: 2 * r * 0.28; radius: height / 2
          color: "transparent"
          border.width: Math.max(1, 1.2 * life.k)
          border.color: "#c8d6e4"
          opacity: (1 - t) * 0.55
          NumberAnimation on t { id: grow; running: false; from: 0; to: 1; duration: 2600; easing.type: Easing.OutQuad }
          Timer {
            running: life.running
            repeat: true
            interval: 1500 + ring.index * 1700
            onTriggered: {
              var m = pond.modelData, e = Number(m.every || 4)
              interval = life.pick(0.6, 1.6) * e * 1000 * 3   // (3 rings: one every `every` s)
              ring.cx = life.wx(life.pick(m.x[0], m.x[1]))
              ring.cy = life.wy(life.pick(m.y[0], m.y[1]))
              grow.restart()
            }
          }
        }
      }
    }
  }

  // ---- Drops: an apple falls now and then, bounces, rolls, lies a while ------
  Repeater {
    model: life.list("drops")
    Image {
      id: drop
      required property var modelData
      readonly property real sz: Number(modelData.size || 22) * life.k
      width: sz; height: sz
      source: life.src(modelData)
      smooth: true
      asynchronous: true
      opacity: 0
      property real fx: 0
      property real fy: 0
      property real ly: 0
      property real lx: 0
      property real spin: 0
      x: fx - sz / 2; y: fy - sz
      Timer {
        running: life.running && !fall.running
        interval: 1000 * life.pick(drop.modelData.every ? drop.modelData.every[0] : 60, drop.modelData.every ? drop.modelData.every[1] : 180)
        onTriggered: {
          var m = drop.modelData, s = m.from[Math.floor(Math.random() * m.from.length)]
          drop.fx = life.wx(s[0]); drop.fy = life.wy(s[1]) + drop.sz / 2
          drop.ly = life.wy(life.pick(m.land[0], m.land[1]))
          drop.lx = drop.fx + (Math.random() < 0.5 ? -1 : 1) * life.pick(12, 34) * life.k
          drop.spin = life.pick(-200, 200)
          drop.rotation = 0
          fall.restart()
        }
      }
      SequentialAnimation {
        id: fall
        NumberAnimation { target: drop; property: "opacity"; to: 1; duration: 150 }
        PauseAnimation { duration: 300 }    // (a tiny sway on the branch first)
        ParallelAnimation {
          NumberAnimation { target: drop; property: "fy"; to: drop.ly; duration: 800; easing.type: Easing.OutBounce }
          NumberAnimation { target: drop; property: "fx"; to: drop.lx; duration: 1500; easing.type: Easing.OutCubic }
          NumberAnimation { target: drop; property: "rotation"; to: drop.spin; duration: 1500; easing.type: Easing.OutCubic }
        }
        PauseAnimation { duration: 25000 }
        NumberAnimation { target: drop; property: "opacity"; to: 0; duration: 2500 }
      }
      Connections {
        target: life
        function onRunningChanged() { if (!life.running) { fall.stop(); drop.opacity = 0 } }
      }
    }
  }
}
