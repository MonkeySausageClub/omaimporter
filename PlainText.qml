import QtQuick
import qs.Commons
import qs.Commons as Commons

// Text that never renders markup. Filenames and drive labels come from the
// card, so nothing shown here may be read as rich text.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.foreground
  font.family: Style.font.family
  font.pixelSize: Style.font.caption
}
