import QtQuick
import qs.Commons
import qs.Commons as Commons

// Single-line text input. Escape or Return hands the keyboard back to the
// panel (finished), so arrow keys drive the grid again.
Rectangle {
  id: field

  property alias text: input.text
  property string placeholder: ""
  property bool selectOnFocus: false
  property bool alert: false
  property color foreground: Commons.Color.foreground
  readonly property bool editing: input.activeFocus

  signal accepted(string text)
  signal edited(string text)
  signal finished()

  function edit() { input.forceActiveFocus() }

  height: Style.space(28)
  radius: Style.cornerRadius > 0 ? height / 4 : 0
  color: Util.alpha(foreground, 0.06)
  border.width: 1
  border.color: input.activeFocus ? Commons.Color.accent
    : alert ? Commons.Color.urgent
    : Util.alpha(foreground, 0.22)

  TextInput {
    id: input
    anchors.fill: parent
    anchors.leftMargin: Style.space(8)
    anchors.rightMargin: Style.space(8)
    verticalAlignment: TextInput.AlignVCenter
    clip: true
    color: field.foreground
    selectionColor: Commons.Color.accent
    selectedTextColor: Commons.Color.background
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    Keys.onEscapePressed: field.finished()
    onAccepted: { field.accepted(text); field.finished() }
    onTextEdited: field.edited(text)
    onActiveFocusChanged: if (activeFocus && field.selectOnFocus) selectAll()
  }

  PlainText {
    anchors.fill: input
    verticalAlignment: Text.AlignVCenter
    visible: input.text === "" && !input.activeFocus
    text: field.placeholder
    color: Util.alpha(field.foreground, 0.62)
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }
}
