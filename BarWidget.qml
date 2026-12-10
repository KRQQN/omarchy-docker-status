import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "krux.docker"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property int maxContainers: 100
  readonly property int maxNameLength: 64

  property bool available: false
  property var containers: []
  property bool popupOpen: false
  property bool showStatus: setting("showStatus", false) === true

  readonly property bool countsShown: showStatus && available

  // Each container lands in exactly one count; restarting is split out of failing.
  readonly property int restartingCount: containers.filter(c => c.state === "restarting").length
  readonly property int issueCount: containers.filter(c => isProblem(c) && c.state !== "restarting").length
  readonly property int runningCount: containers.filter(c => c.state === "running" && !isProblem(c)).length
  readonly property int stoppedCount: containers.length - runningCount - restartingCount - issueCount

  // The shell's palette has no green, so take it from the theme's colors.toml.
  property color upColor: Commons.Color.accent

  readonly property string summaryText: strings.t("summary")
    .arg(Commons.I18n.formatNumber(runningCount))
    .arg(Commons.I18n.formatNumber(restartingCount))
    .arg(Commons.I18n.formatNumber(issueCount))
    .arg(Commons.I18n.formatNumber(stoppedCount))

  function close() { popupOpen = false }

  // Set locally for an instant response; shell.json keeps it across restarts.
  function setShowStatus(on) {
    showStatus = on
    root.bar.run("omarchy bar set krux.docker showStatus " + (on ? "true" : "false") + " --json")
  }

  // Docker names are [a-zA-Z0-9][a-zA-Z0-9_.-]*; anything else never reaches a shell.
  function openLogs(name) {
    if (!/^[A-Za-z0-9][A-Za-z0-9_.-]*$/.test(name)) {
      console.warn("krux.docker: refusing to open logs for an unexpected container name")
      return
    }
    // A stopped container's log ends at once, so hold the window until a key is pressed.
    var script = 'docker logs -f --tail 200 "$1"; echo; read -rsn1 -p "Press any key to close"'
    root.close()
    root.bar.run("omarchy-launch-tui --title=" + Util.shellQuote(name) + " bash -c "
      + Util.shellQuote(script) + " _ " + Util.shellQuote(name))
  }

  // Watch Docker only while the bar shows its counts; the card lists containers when it opens.
  function syncEvents() {
    if (showStatus) {
      if (!eventsProc.running) eventsProc.running = true
      return
    }
    retry.stop()
    eventsProc.running = false
  }

  onShowStatusChanged: syncEvents()
  Component.onCompleted: syncEvents()

  function applyThemeColors(raw) {
    var match = /^\s*(?:green|color2)\s*=\s*["']?(#[0-9A-Fa-f]{6})/m.exec(String(raw || ""))
    upColor = match ? match[1] : Commons.Color.accent
  }

  function isProblem(c) {
    // docker ps has no exit-code column; it lives in the status text, e.g. "Exited (1) 2 minutes ago".
    var exited = /^Exited \((\d+)\)/.exec(c.status)
    return c.state === "restarting" || c.state === "dead" || c.status.indexOf("(unhealthy)") !== -1
      || (exited !== null && exited[1] !== "0")
  }

  function refresh() {
    if (!listProc.running) listProc.running = true
  }

  function parseListing(output) {
    var rows = []
    var lines = String(output || "").split("\n")
    for (var i = 0; i < lines.length && rows.length < maxContainers; i++) {
      var parts = lines[i].split("\t")
      if (parts.length < 3) continue
      rows.push({
        name: parts[0].slice(0, maxNameLength),
        state: parts[1].slice(0, 16),
        status: parts[2].slice(0, maxNameLength)
      })
    }
    rows.sort((a, b) => (a.state === "running") === (b.state === "running")
      ? a.name.localeCompare(b.name)
      : (a.state === "running" ? -1 : 1))
    containers = rows
  }

  Process {
    id: listProc
    command: ["docker", "ps", "-a", "--format", "{{.Names}}\t{{.State}}\t{{.Status}}"]
    stdout: StdioCollector {
      id: listOut
      waitForEnd: true
    }
    onExited: function(exitCode) {
      root.available = exitCode === 0
      if (exitCode !== 0) {
        console.warn("krux.docker: docker ps exited with", exitCode)
        root.containers = []
        return
      }
      root.parseListing(listOut.text)
    }
  }

  // Docker pushes container changes as events, so the widget reacts without polling.
  Process {
    id: eventsProc
    command: ["docker", "events", "--filter", "type=container", "--format", "{{.Action}}"]
    stdout: SplitParser {
      onRead: debounce.restart()
    }
    onStarted: root.refresh()
    onExited: function(exitCode) {
      // Turning the counts off stops the stream on purpose; that is not an outage.
      if (!root.showStatus) return
      console.warn("krux.docker: docker events exited with", exitCode, "- retrying")
      root.available = false
      root.containers = []
      retry.start()
    }
  }

  FileView {
    id: themeColors
    path: Commons.Color.currentThemePath + "/colors.toml"
    onLoaded: root.applyThemeColors(themeColors.text())
    onLoadFailed: function(error) {
      console.warn("krux.docker: could not read theme colors:", error)
      root.upColor = Commons.Color.accent
    }
  }

  // A theme switch repoints the current theme, which the shell signals by recoloring.
  Connections {
    target: Commons.Color
    function onForegroundChanged() { themeColors.reload() }
  }

  // Bursts of events (compose up/down) collapse into one listing.
  Timer {
    id: debounce
    interval: 300
    onTriggered: root.refresh()
  }

  // Docker daemon stopped or restarted: reconnect the event stream.
  Timer {
    id: retry
    interval: 30000
    onTriggered: if (root.showStatus) eventsProc.running = true
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰡨"
    labelVisible: !root.countsShown
    hasVisualContent: true
    fixedWidth: root.countsShown ? counts.implicitWidth + button.horizontalMargin * 2 : -1
    dimmed: root.showStatus && !root.available
    tooltipText: !root.showStatus ? strings.t("title")
      : root.available ? root.summaryText : strings.t("unavailable")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.bar.run("omarchy-launch-tui lazydocker")
        return
      }
      if (!root.popupOpen) root.refresh()
      root.popupOpen = !root.popupOpen
    }
  }

  component Count: Item {
    property color tint
    property int value
    anchors.verticalCenter: parent.verticalCenter
    implicitWidth: Math.max(countText.implicitWidth, Style.space(10))
    implicitHeight: countText.implicitHeight

    Text {
      id: countText
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      textFormat: Text.PlainText
      text: Commons.I18n.formatNumber(parent.value)
      color: button.foreground
      font.family: button.fontFamily
      font.pixelSize: button.fontSize
      font.weight: Font.DemiBold
    }
    // Placed from the baseline so the line hugs the digits instead of the bar's edge.
    Rectangle {
      y: countText.baselineOffset + Style.space(3)
      width: parent.width
      height: 2
      color: parent.tint
    }
  }

  Row {
    id: counts
    visible: root.countsShown
    anchors.centerIn: button
    spacing: Style.space(5)

    Text {
      anchors.verticalCenter: parent.verticalCenter
      rightPadding: Style.space(3)
      textFormat: Text.PlainText
      text: "󰡨"
      color: Qt.alpha(button.foreground, 0.6)
      font.family: button.fontFamily
      font.pixelSize: button.fontSize
    }
    // Stopped is left to the tooltip and card to keep the bar to three numbers.
    Count { tint: root.upColor; value: root.runningCount }
    Count { tint: Commons.Color.warning; value: root.restartingCount }
    Count { tint: Commons.Color.urgent; value: root.issueCount }
  }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  component PlainText: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(340))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Flickable {
      anchors.fill: parent
      contentHeight: column.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds

      Column {
        id: column
        width: parent.width
        spacing: Style.space(6)

        PlainText {
          width: parent.width
          text: strings.t("title")
          font.pixelSize: Style.font.subtitle
          font.bold: true
        }

        // A compact row: the stock Toggle is sized for full panels and dwarfs this card.
        Item {
          width: parent.width
          height: Math.max(toggleLabel.implicitHeight, toggleSwitch.implicitHeight)

          PlainText {
            id: toggleLabel
            anchors.left: parent.left
            anchors.right: toggleSwitch.left
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("showStatus")
          }
          ToggleSwitch {
            id: toggleSwitch
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            trackHeight: Style.space(16)
            cursorRing: false
            checked: root.showStatus
            onToggled: root.setShowStatus(!root.showStatus)
          }
        }

        PlainText {
          width: parent.width
          opacity: 0.7
          text: !root.available ? strings.t("unavailable")
            : root.containers.length === 0 ? strings.t("empty")
            : root.summaryText
        }

        Repeater {
          model: root.containers

          delegate: Item {
            required property var modelData
            width: column.width
            height: rowContent.implicitHeight + Style.space(6)

            Rectangle {
              anchors.fill: parent
              anchors.leftMargin: -Style.space(4)
              anchors.rightMargin: -Style.space(4)
              radius: Style.cornerRadius > 0 ? Style.space(4) : 0
              color: Qt.alpha(Commons.Color.popups.text, 0.1)
              visible: rowMouse.containsMouse
            }

            Row {
              id: rowContent
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width
              spacing: Style.space(8)

              Rectangle {
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(8)
                height: width
                radius: width / 2
                color: modelData.state === "restarting" ? Commons.Color.warning
                  : root.isProblem(modelData) ? Commons.Color.urgent
                  : modelData.state === "running" ? root.upColor
                  : Commons.Color.muted
              }

              PlainText {
                width: parent.width * 0.5
                text: modelData.name
                opacity: modelData.state === "running" || rowMouse.containsMouse ? 1 : 0.6
              }

              PlainText {
                width: parent.width * 0.5 - Style.space(16)
                text: modelData.status
                opacity: 0.6
                horizontalAlignment: Text.AlignRight
              }
            }

            MouseArea {
              id: rowMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.openLogs(modelData.name)
            }
          }
        }
      }
    }
  }
}
