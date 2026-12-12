import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "krqqn.docker-status"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property int maxContainers: 100
  readonly property int maxNameLength: 64
  readonly property int listTimeoutMs: 10000

  property bool available: false
  property var containers: []
  property bool popupOpen: false
  property bool refreshPending: false
  // -1 until a key or the pointer picks a row, so opening the card marks nothing.
  property int selectedIndex: -1

  readonly property bool showStatus: setting("showStatus", false) === true
  // A row of numbers doesn't fit across a vertical bar; the tooltip still has them.
  readonly property bool countsShown: showStatus && available && !vertical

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

  // open, close and opened let `omarchy-shell shell toggle krqqn.docker-status` drive the card from a hotkey.
  readonly property bool opened: popupOpen

  function open() {
    refresh()
    selectedIndex = -1
    popupOpen = true
  }

  function close() { popupOpen = false }

  function toggle() {
    if (popupOpen) close()
    else open()
  }

  // Written inline the way the clock saves its format, so every bar on every monitor follows.
  function setShowStatus(on) {
    var entry = { id: root.moduleName }
    for (var key in root.settings) if (key !== "id") entry[key] = root.settings[key]
    entry.showStatus = on
    root.settings = entry
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function moveSelection(step) {
    if (containers.length === 0) return
    if (selectedIndex < 0) selectedIndex = step > 0 ? 0 : containers.length - 1
    else selectedIndex = Math.max(0, Math.min(containers.length - 1, selectedIndex + step))
    ensureVisible(selectedIndex)
  }

  function ensureVisible(index) {
    var row = rows.itemAt(index)
    if (!row) return
    if (row.y < list.contentY) list.contentY = row.y
    else if (row.y + row.height > list.contentY + list.height) list.contentY = row.y + row.height - list.height
  }

  function openSelected() {
    if (selectedIndex >= 0 && selectedIndex < containers.length) openLogs(containers[selectedIndex].name)
  }

  // Docker names are [a-zA-Z0-9][a-zA-Z0-9_.-]*; anything else never reaches a shell.
  function openLogs(name) {
    if (!/^[A-Za-z0-9][A-Za-z0-9_.-]*$/.test(name)) {
      console.warn("krqqn.docker-status: refusing to open logs for an unexpected container name")
      return
    }
    // A stopped container's log ends at once, so hold the window until a key is pressed.
    var script = 'docker logs -f --tail 200 "$1"; echo; read -rsn1 -p "Press any key to close"'
    close()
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
  onContainersChanged: if (selectedIndex >= containers.length) selectedIndex = containers.length - 1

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

  // A refresh asked for mid-listing would otherwise be lost and leave the counts stale.
  function refresh() {
    if (listProc.running) refreshPending = true
    else listProc.running = true
  }

  function parseListing(output) {
    var rows = []
    var lines = String(output || "").split("\n")
    for (var i = 0; i < lines.length && rows.length < maxContainers; i++) {
      var parts = lines[i].split("\t")
      if (parts.length < 3) continue
      rows.push({
        // Kept whole: the logs command needs the exact name, and the row elides it for display.
        name: parts[0],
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
    // --last caps the listing at the source, so the collected output stays small however many containers exist.
    command: ["docker", "ps", "-a", "--last", String(root.maxContainers),
      "--format", "{{.Names}}\t{{.State}}\t{{.Status}}"]
    stdout: StdioCollector {
      id: listOut
      waitForEnd: true
    }
    onStarted: listWatchdog.restart()
    onExited: function(exitCode) {
      listWatchdog.stop()
      root.available = exitCode === 0
      if (exitCode !== 0) {
        console.warn("krqqn.docker-status: docker ps exited with", exitCode)
        root.containers = []
      } else {
        root.parseListing(listOut.text)
      }
      if (root.refreshPending) {
        root.refreshPending = false
        // Deferred: the process still reports running while it signals exit.
        Qt.callLater(root.refresh)
      }
    }
  }

  // Docker pushes container changes as events, so the widget reacts without polling. Only
  // lifecycle and health changes are asked for: health checks alone emit exec_* events
  // every few seconds, none of which change a count.
  Process {
    id: eventsProc
    command: ["docker", "events", "--filter", "type=container",
      "--filter", "event=create", "--filter", "event=start", "--filter", "event=restart",
      "--filter", "event=stop", "--filter", "event=die", "--filter", "event=kill",
      "--filter", "event=pause", "--filter", "event=unpause", "--filter", "event=destroy",
      "--filter", "event=rename", "--filter", "event=health_status",
      "--format", "{{.Action}}"]
    stdout: SplitParser {
      onRead: debounce.restart()
    }
    onStarted: root.refresh()
    onExited: function(exitCode) {
      // Turning the counts off stops the stream on purpose; that is not an outage.
      if (!root.showStatus) return
      console.warn("krqqn.docker-status: docker events exited with", exitCode, "- retrying")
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
      console.warn("krqqn.docker-status: could not read theme colors:", error)
      root.upColor = Commons.Color.accent
    }
  }

  // A theme switch replaces the theme folder and pushes its palette to the shell; any
  // palette color changing is the signal to read the new colors.toml.
  Connections {
    target: Commons.Color
    function onForegroundChanged() { themeColors.reload() }
    function onBackgroundChanged() { themeColors.reload() }
    function onAccentChanged() { themeColors.reload() }
  }

  // Bursts of events (compose up/down) collapse into one listing.
  Timer {
    id: debounce
    interval: 300
    onTriggered: root.refresh()
  }

  // A hung Docker endpoint would otherwise keep the listing running and every refresh queued forever.
  Timer {
    id: listWatchdog
    interval: root.listTimeoutMs
    onTriggered: {
      console.warn("krqqn.docker-status: docker ps timed out, stopping it")
      listProc.running = false
    }
  }

  // Docker daemon stopped or restarted: reconnect the event stream.
  Timer {
    id: retry
    interval: 30000
    onTriggered: if (root.showStatus) eventsProc.running = true
  }

  ShellIpc {
    target: "krqqn.docker-status"

    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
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
      root.toggle()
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

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.popupOpen
    focusTarget: keys
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)

    PanelKeyCatcher {
      id: keys
      anchors.fill: parent
      onMoveRequested: function(dx, dy) { if (dy !== 0) root.moveSelection(dy) }
      onActivateRequested: root.openSelected()
      onCloseRequested: root.close()
      onTextKey: function(t) { if (t === "s" || t === "S") root.setShowStatus(!root.showStatus) }

      Flickable {
        id: list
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
            elide: Text.ElideNone
            wrapMode: Text.Wrap
            text: !root.available ? strings.t("unavailable")
              : root.containers.length === 0 ? strings.t("empty")
              : root.summaryText
          }

          Repeater {
            id: rows
            model: root.containers

            delegate: Item {
              required property var modelData
              required property int index
              readonly property bool selected: index === root.selectedIndex
              width: column.width
              height: rowContent.implicitHeight + Style.space(6)

              Rectangle {
                anchors.fill: parent
                anchors.leftMargin: -Style.space(4)
                anchors.rightMargin: -Style.space(4)
                radius: Style.cornerRadius > 0 ? Style.space(4) : 0
                color: Qt.alpha(Commons.Color.popups.text, 0.1)
                visible: parent.selected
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
                  width: parent.width * 0.45
                  text: modelData.name
                  opacity: modelData.state === "running" || selected ? 1 : 0.6
                }

                PlainText {
                  width: parent.width - x
                  text: modelData.status
                  opacity: 0.6
                  horizontalAlignment: Text.AlignRight
                }
              }

              MouseArea {
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                // Movement, not containment: a list scrolled by j/k under a resting
                // pointer must not have its selection pulled back to that row.
                onPositionChanged: root.selectedIndex = index
                onClicked: root.openLogs(modelData.name)
              }
            }
          }

          PlainText {
            width: parent.width
            opacity: 0.45
            font.pixelSize: Style.font.caption
            text: strings.t("keys")
          }
        }
      }
    }
  }
}
