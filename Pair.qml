import QtQuick
import qs.Ui
import qs.Commons

// Two switches side by side (the bar panel).
Row {
  id: pair
  property string leftLabel
  property string rightLabel
  property bool leftOn
  property bool rightOn
  property bool leftEnabled: true
  property bool rightEnabled: true
  property color foreground
  property string fontFamily
  signal leftClicked()
  signal rightClicked()
  spacing: Style.space(8)
  Toggle {
    width: (pair.width - pair.spacing) / 2
    label: pair.leftLabel
    checked: pair.leftOn
    enabled: pair.leftEnabled
    opacity: enabled ? 1.0 : 0.5
    foreground: pair.foreground
    fontFamily: pair.fontFamily
    onClicked: pair.leftClicked()
  }
  Toggle {
    width: (pair.width - pair.spacing) / 2
    label: pair.rightLabel
    checked: pair.rightOn
    enabled: pair.rightEnabled
    opacity: enabled ? 1.0 : 0.5
    foreground: pair.foreground
    fontFamily: pair.fontFamily
    onClicked: pair.rightClicked()
  }
}
