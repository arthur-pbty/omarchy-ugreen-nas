import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Nas.js" as Nas

// UGREEN NAS in the bar. Everything goes over SSH with key authentication:
// bin/collect.sh is piped to the NAS on each refresh and prints what it can
// read without root. Docker, SMART and power actions use `sudo -n` on the
// NAS and only appear when a sudo rule allows them (see README).
BarWidget {
  id: root
  moduleName: "arthur-pbty.ugreen-nas"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---------------------------------------------------------------- settings
  readonly property string sshTarget: Nas.sshTarget(setting("user", ""), setting("host", ""))
  readonly property string hostOnly: String(setting("host", ""))
  readonly property int sshPort: Math.max(1, Math.min(65535, Number(setting("port", 22)) || 22))
  readonly property int refreshSec: Math.max(10, Math.min(600, Number(setting("refreshIntervalSec", 30)) || 30))
  readonly property string webUrl: Nas.webUrl(setting("webUrl", ""), hostOnly)
  readonly property string barLabel: String(setting("barLabel", "volume"))
  readonly property bool notify: setting("notifications", "On") === "On"
  readonly property var alertOpts: ({
    volumeWarn: Number(setting("volumeWarnPercent", 90)) || 90,
    tempWarn: Number(setting("cpuTempWarn", 75)) || 75,
    diskTempWarn: Number(setting("diskTempWarn", 50)) || 50
  })
  readonly property string helper: "sudo -n /usr/local/sbin/omarchy-nas-helper"
  readonly property string cacheDir: Quickshell.env("HOME") + "/.cache/arthur-pbty.ugreen-nas"
  readonly property string collectScript: Qt.resolvedUrl("bin/collect.sh").toString().replace(/^file:\/\//, "")

  // ---------------------------------------------------------------- state
  property var snap: Nas.parse("")
  property bool everLoaded: false
  property bool online: false
  property string errorKind: ""      // "", "auth", "unreachable", "timeout", "config", "other"
  property string errorText: ""
  property double lastUpdate: 0
  property var alertList: []
  property string lastAlertKeys: ""
  property string savedMac: ""
  property bool popupOpen: false
  property string pendingConfirm: ""
  property string busyAction: ""

  readonly property var vol: Nas.mainVolume(snap)
  readonly property bool hasCrit: alertList.some(function(a) { return a.level === "crit" })
  readonly property bool hasWarn: alertList.length > 0
  readonly property string mac: snap.net.mac !== "" ? snap.net.mac : savedMac

  function close() { popupOpen = false; pendingConfirm = "" }

  function sshArgs() {
    return ["ssh", "-p", String(sshPort),
      "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "LogLevel=ERROR",
      "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
      "-o", "ControlMaster=auto", "-o", "ControlPersist=180",
      "-o", "ControlPath=" + cacheDir + "/cm-%C"]
  }

  function refresh() {
    if (poll.running || previewFile !== "") return
    if (sshTarget === "") { errorKind = "config"; online = false; return }
    poll.command = Nas.bounded(sshArgs().concat([sshTarget, "bash", "-s"]), {
      dir: cacheDir, stdin: collectScript, deadline: Nas.POLL_DEADLINE_SEC,
      maxOut: Nas.MAX_STDOUT, maxErr: Nas.MAX_STDERR })
    poll.running = true
  }

  // Run a fixed command on the NAS. `remote` is built only from constants and
  // validated names, never from free text. Its stdout is not used.
  function remote(action, remoteCommand) {
    if (act.running || sshTarget === "") return
    busyAction = action
    act.command = Nas.bounded(sshArgs().concat([sshTarget, remoteCommand]), {
      dir: cacheDir, deadline: Nas.ACTION_DEADLINE_SEC, maxOut: 0, maxErr: Nas.MAX_STDERR })
    act.running = true
  }

  function containerAction(name, verb) {
    if (!Nas.validName(name) || ["start", "stop", "restart"].indexOf(verb) < 0) return
    remote(verb + ":" + name, snap.caps.dockerHelper
      ? root.helper + " docker " + verb + " " + name
      : "docker " + verb + " -- " + name)
  }

  function power(verb) {
    if (pendingConfirm !== verb) { pendingConfirm = verb; confirmTimer.restart(); return }
    pendingConfirm = ""
    remote(verb, root.helper + " " + (verb === "reboot" ? "reboot" : "poweroff"))
  }

  function wake() {
    if (mac === "") return
    Quickshell.execDetached(["/usr/bin/python3", "-c",
      "import socket,sys\nm=bytes.fromhex(sys.argv[1].replace(':',''))\n" +
      "s=socket.socket(socket.AF_INET,socket.SOCK_DGRAM)\ns.setsockopt(socket.SOL_SOCKET,socket.SO_BROADCAST,1)\n" +
      "[s.sendto(b'\\xff'*6+m*16,('255.255.255.255',p)) for p in (7,9)]", mac])
    notifyUser(strings.t("notify.wolTitle"), strings.t("notify.wolBody").arg(mac))
  }

  function openWeb() { if (webUrl !== "") Quickshell.execDetached(["xdg-open", webUrl]) }

  function openTerminal(dir) {
    var cmd = sshArgs().concat(["-t", sshTarget])
    if (dir && /^\/volume[0-9]+\/[A-Za-z0-9 ._@+-]+$/.test(dir)) cmd.push("cd '" + dir + "' && exec $SHELL -l")
    Quickshell.execDetached(["xdg-terminal-exec", "--app-id=org.omarchy.terminal"].concat(cmd))
    close()
  }

  function copy(text) {
    Quickshell.execDetached(["wl-copy", "--", String(text)])
    notifyUser(strings.t("notify.copied"), String(text))
  }

  // Notification text may carry names read from the NAS: keep it plain.
  function plain(s) { return String(s).replace(/[<>&]/g, "") }
  function notifyUser(title, body) {
    Quickshell.execDetached(["omarchy-notification-send", plain(title), plain(body)])
  }

  function alertText(a) { return strings.t(a.key).arg(a.arg) }

  function fmtBytes(n) {
    var b = Nas.bytes(n)
    return strings.t("unit.bytes").arg(Commons.I18n.formatNumber(b.value, b.decimals)).arg(b.unit)
  }
  function fmtRate(n) {
    var b = Nas.bytes(n)
    return strings.t("unit.rate").arg(Commons.I18n.formatNumber(b.value, b.decimals)).arg(b.unit)
  }
  function fmtUptime(s) {
    var d = Nas.duration(s)
    if (d.days > 0) return strings.t("uptime.days").arg(d.days).arg(d.hours)
    return strings.t("uptime.hours").arg(d.hours).arg(d.minutes)
  }
  function pct(n) { return Commons.I18n.formatNumber(Math.round(n), 0) + "%" }

  function onSnapshot(s) {
    var wasOnline = online
    snap = s
    online = true
    everLoaded = true
    errorKind = ""
    errorText = ""
    lastUpdate = Date.now()
    alertList = Nas.alerts(s, alertOpts)
    if (s.net.mac !== "" && s.net.mac !== savedMac) { savedMac = s.net.mac; stateFile.setText(JSON.stringify({ mac: s.net.mac }) + "\n") }

    var keys = alertList.map(function(a) { return a.key + a.arg.replace(/[0-9.%°C ()]+$/, "") }).sort().join("|")
    if (notify && keys !== lastAlertKeys && alertList.length > 0) {
      var fresh = alertList.filter(function(a) { return lastAlertKeys.indexOf(a.key + a.arg.replace(/[0-9.%°C ()]+$/, "")) < 0 })
      if (fresh.length > 0) notifyUser(strings.t("notify.alertTitle").arg(s.host.name || hostOnly), fresh.map(alertText).join("\n"))
    }
    lastAlertKeys = keys
    if (notify && !wasOnline && offlineNotified) notifyUser(strings.t("notify.backTitle").arg(s.host.name || hostOnly), "")
    offlineNotified = false
  }
  property bool offlineNotified: false

  function onFailure(code, err) {
    online = false
    err = String(err || "").trim()
    errorText = err.split("\n").filter(function(l) { return !/^\*\*/.test(l) && l.trim() !== "" }).slice(-2).join(" ").slice(0, 200)
    if (/Permission denied|publickey|Host key verification/i.test(err)) errorKind = "auth"
    else if (Nas.timedOut(code)) errorKind = "timeout"
    else if (code === 255) errorKind = "unreachable"
    else errorKind = "other"
    if (notify && everLoaded && !offlineNotified && errorKind === "unreachable") {
      offlineNotified = true
      notifyUser(strings.t("notify.offlineTitle").arg(snap.host.name || hostOnly), strings.t("notify.offlineBody"))
    }
  }

  // ---------------------------------------------------------------- processes
  // Preview: `omarchy agent look plugin <dir> --set previewFile=test/sample.txt`
  // shows a recorded collector output instead of polling the NAS.
  property string previewFile: String(setting("previewFile", ""))
  FileView {
    path: root.previewFile === "" ? "" : Qt.resolvedUrl(root.previewFile)
    printErrors: false
    onLoaded: root.onSnapshot(Nas.parse(text()))
  }

  FileView {
    id: stateFile
    path: root.cacheDir + "/state.json"
    printErrors: false
    onLoaded: {
      try { var j = JSON.parse(text()); root.savedMac = Nas.normalizeMac(j.mac) } catch (e) {}
    }
  }

  Process {
    id: poll
    stdout: StdioCollector { id: pollOut; waitForEnd: true }
    stderr: StdioCollector { id: pollErr; waitForEnd: true }
    onExited: function(exitCode) {
      var s = Nas.parse(pollOut.text)
      if (exitCode === 0 && s.complete) root.onSnapshot(s)
      else root.onFailure(exitCode, pollErr.text)
    }
  }

  Process {
    id: act
    stderr: StdioCollector { id: actErr; waitForEnd: true }
    onExited: function(exitCode) {
      var what = root.busyAction
      root.busyAction = ""
      if (exitCode !== 0 && what !== "reboot" && what !== "poweroff")
        root.notifyUser(strings.t("notify.actionFailed").arg(what),
          Nas.timedOut(exitCode) ? strings.t("notify.actionTimeout").arg(Nas.ACTION_DEADLINE_SEC)
                                 : String(actErr.text).trim().slice(0, 200))
      else if (what === "reboot" || what === "poweroff")
        root.notifyUser(strings.t("notify." + what).arg(root.snap.host.name || root.hostOnly), "")
      refreshSoon.restart()
    }
  }

  Timer {
    id: ticker
    interval: (root.popupOpen ? 5 : root.refreshSec) * 1000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }
  IpcHandler {
    target: "arthur-pbty.ugreen-nas"
    function toggle(): void { root.popupOpen = !root.popupOpen }
    function open(): void { root.popupOpen = true }
    function close(): void { root.close() }
    function refresh(): string { root.refresh(); return "ok" }
    function status(): string {
      if (!root.online) return "offline: " + (root.errorKind || "no data yet")
      return root.snap.host.name + " cpu " + root.snap.cpu.usage + "%"
        + (root.vol ? " " + root.vol.mount + " " + root.vol.percent + "%" : "")
        + (root.alertList.length ? " alerts: " + root.alertList.map(root.alertText).join("; ") : "")
    }
    function diagnose(): string {
      return JSON.stringify({ target: root.sshTarget, port: root.sshPort, online: root.online,
        errorKind: root.errorKind, errorText: root.errorText, lastUpdate: root.lastUpdate,
        caps: root.snap.caps, mac: root.mac, script: root.collectScript })
    }
  }
  Timer { id: refreshSoon; interval: 1500; onTriggered: root.refresh() }
  Timer { id: confirmTimer; interval: 4000; onTriggered: root.pendingConfirm = "" }

  onPopupOpenChanged: if (popupOpen) refresh()

  // ---------------------------------------------------------------- bar
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    // nf-md-nas / nf-md-lan_disconnect
    readonly property string glyph: root.online || !root.everLoaded ? "\u{F08F3}" : "\u{F0319}"
    readonly property string label: {
      if (!root.online || root.vertical) return ""
      if (root.barLabel === "volume" && root.vol) return " " + root.pct(root.vol.percent)
      if (root.barLabel === "cpu") return " " + root.pct(root.snap.cpu.usage)
      if (root.barLabel === "network") return " \u{F0045}" + root.fmtRate(root.snap.net.rxRate)
      return ""
    }
    text: glyph + label
    active: root.hasCrit || (root.everLoaded && !root.online)
    foreground: root.hasWarn && !root.hasCrit ? Commons.Color.warning : (root.bar ? root.bar.barForeground : Commons.Color.foreground)
    dimmed: !root.everLoaded && root.errorKind !== ""
    tooltipText: {
      if (!root.online) return strings.t("tooltip.offline").arg(root.hostOnly)
      var t = strings.t("tooltip.summary").arg(root.snap.host.name).arg(root.pct(root.snap.cpu.usage))
        .arg(root.pct(root.snap.mem.total > 0 ? 100 * (1 - root.snap.mem.available / root.snap.mem.total) : 0))
      if (root.vol) t += "\n" + strings.t("tooltip.volume").arg(root.vol.mount).arg(root.fmtBytes(root.vol.avail)).arg(root.pct(root.vol.percent))
      if (root.alertList.length > 0) t += "\n" + root.alertList.map(root.alertText).join("\n")
      return t
    }
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) root.refresh()
      else if (mouseButton === Qt.MiddleButton) root.openWeb()
      else root.popupOpen = !root.popupOpen
    }
  }

  // ---------------------------------------------------------------- popup
  readonly property color fg: Commons.Color.popups.text
  readonly property color dim: Qt.darker(Commons.Color.popups.text, 1.5)
  readonly property color okColor: Commons.Color.accent
  readonly property color goodDot: Commons.Color.popups.text
  readonly property color warnColor: Commons.Color.warning
  readonly property color critColor: Commons.Color.urgent

  component Label: Text {
    textFormat: Text.PlainText
    color: root.fg
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    elide: Text.ElideRight
  }

  component Meter: Item {
    id: meter
    property string icon: ""
    property string title: ""
    property string detail: ""
    property real value: 0      // 0..100
    property color barColor: value >= 90 ? root.critColor : value >= 75 ? root.warnColor : root.okColor
    width: parent ? parent.width : 0
    implicitHeight: meterCol.implicitHeight
    Column {
      id: meterCol
      width: parent.width
      spacing: Style.space(3)
      Item {
        width: parent.width
        implicitHeight: meterTitle.implicitHeight
        Label { id: meterTitle; text: meter.icon + "  " + meter.title; elide: Text.ElideNone }
        Label {
          anchors.right: parent.right
          anchors.left: meterTitle.right
          anchors.leftMargin: Style.space(8)
          horizontalAlignment: Text.AlignRight
          text: meter.detail
          color: root.dim
          font.pixelSize: Style.font.bodySmall
        }
      }
      Rectangle {
        width: parent.width
        height: Style.space(4)
        radius: height / 2
        color: Util.alpha(root.fg, 0.12)
        Rectangle {
          height: parent.height
          radius: parent.radius
          width: parent.width * Math.max(0, Math.min(1, meter.value / 100))
          color: meter.barColor
          Behavior on width { NumberAnimation { duration: Style.duration(220); easing.type: Easing.OutCubic } }
        }
      }
    }
  }

  component Section: PanelSectionHeader {
    width: parent ? parent.width : 0
    foreground: root.fg
    topPadding: Style.space(6)
  }

  component Dot: Rectangle {
    width: Style.space(7); height: width; radius: width / 2
  }

  component ActionChip: Button {
    property string glyph: ""
    property string label: ""
    property bool danger: false
    iconText: glyph
    text: label
    bordered: true
    foreground: danger ? root.critColor : root.fg
    accent: danger ? root.critColor : Commons.Color.accent
    fontSize: Style.font.bodySmall
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(440))
    contentHeight: popup.fittedContentHeight(column.implicitHeight, Style.space(820))

    Flickable {
      anchors.fill: parent
      contentHeight: column.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds

      Column {
        id: column
        width: parent.width
        spacing: Style.space(7)

        // ---- header
        Item {
          width: parent.width
          implicitHeight: headerCol.implicitHeight
          Text {
            id: headerIcon
            text: "\u{F08F3}"
            color: root.online ? (root.hasCrit ? root.critColor : root.hasWarn ? root.warnColor : root.fg) : root.critColor
            font.family: Style.font.family
            font.pixelSize: Style.font.display
            anchors.verticalCenter: parent.verticalCenter
          }
          Column {
            id: headerCol
            anchors.left: headerIcon.right
            anchors.leftMargin: Style.space(10)
            anchors.right: parent.right
            spacing: Style.space(1)
            Label {
              width: parent.width
              text: (root.snap.host.name || root.hostOnly) + (root.snap.host.model ? "  ·  " + root.snap.host.model : "")
              font.pixelSize: Style.font.title
              font.bold: true
            }
            Label {
              width: parent.width
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              text: root.online
                ? strings.t("header.online").arg(root.fmtUptime(root.snap.host.uptime)).arg(root.snap.net.ip || root.hostOnly)
                : strings.t("header.offline")
            }
            Label {
              width: parent.width
              visible: root.online
              color: root.dim
              font.pixelSize: Style.font.caption
              text: root.snap.host.os + " · " + root.snap.host.kernel
            }
          }
        }

        // ---- offline / errors
        Column {
          width: parent.width
          spacing: Style.space(6)
          visible: !root.online && root.errorKind !== ""
          Label {
            width: parent.width
            wrapMode: Text.Wrap
            color: root.critColor
            text: strings.t("error." + (root.errorKind || "other")).arg(root.sshTarget || root.hostOnly)
          }
          Label {
            width: parent.width
            visible: root.errorText !== ""
            wrapMode: Text.Wrap
            color: root.dim
            font.pixelSize: Style.font.caption
            text: root.errorText
          }
          Flow {
            width: parent.width
            spacing: Style.space(6)
            ActionChip { glyph: "\u{F0450}"; label: strings.t("action.retry"); onClicked: root.refresh() }
            ActionChip { visible: root.mac !== ""; glyph: "\u{F06A5}"; label: strings.t("action.wake"); onClicked: root.wake() }
            ActionChip {
              visible: root.errorKind === "auth"
              glyph: "\u{F018D}"; label: strings.t("action.runKeyCmd")
              onClicked: {
                Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation",
                  "ssh-copy-id -p " + root.sshPort + " " + root.sshTarget])
                root.close()
              }
            }
            ActionChip {
              visible: root.errorKind === "auth"
              glyph: "\u{F018F}"; label: strings.t("action.copyKeyCmd")
              onClicked: root.copy("ssh-copy-id -p " + root.sshPort + " " + root.sshTarget)
            }
          }
        }

        // ---- alerts
        Repeater {
          model: root.online ? root.alertList : []
          delegate: Item {
            required property var modelData
            width: column.width
            implicitHeight: alertLabel.implicitHeight + Style.space(8)
            Rectangle {
              anchors.fill: parent
              radius: Style.cornerRadius
              color: Util.alpha(modelData.level === "crit" ? root.critColor : root.warnColor, 0.14)
            }
            Label {
              id: alertLabel
              anchors.verticalCenter: parent.verticalCenter
              x: Style.space(8)
              width: parent.width - Style.space(16)
              color: modelData.level === "crit" ? root.critColor : root.warnColor
              text: "\u{F0026}  " + root.alertText(modelData)
            }
          }
        }

        // ---- meters
        Column {
          width: parent.width
          spacing: Style.space(8)
          visible: root.online

          Meter {
            icon: "\u{F0EE0}"
            title: strings.t("meter.cpu")
            value: root.snap.cpu.usage
            detail: strings.t("meter.cpuDetail").arg(root.pct(root.snap.cpu.usage))
              .arg(Commons.I18n.formatNumber(root.snap.cpu.load1, 2))
              .arg(Nas.maxTemp(root.snap) >= 0 ? Nas.maxTemp(root.snap) + "°C" : "–")
          }
          Meter {
            readonly property real used: root.snap.mem.total - root.snap.mem.available
            icon: "\u{F035B}"
            title: strings.t("meter.ram")
            value: root.snap.mem.total > 0 ? 100 * used / root.snap.mem.total : 0
            detail: root.fmtBytes(used) + " / " + root.fmtBytes(root.snap.mem.total)
          }
          Repeater {
            model: root.snap.volumes
            delegate: Meter {
              required property var modelData
              width: column.width
              icon: "\u{F01BC}"
              title: modelData.mount
              value: modelData.percent
              barColor: modelData.percent >= root.alertOpts.volumeWarn ? root.critColor : modelData.percent >= root.alertOpts.volumeWarn - 10 ? root.warnColor : root.okColor
              detail: strings.t("meter.volDetail").arg(root.fmtBytes(modelData.used)).arg(root.fmtBytes(modelData.size)).arg(root.fmtBytes(modelData.avail))
            }
          }
          Item {
            width: parent.width
            implicitHeight: netLabel.implicitHeight
            Label { id: netLabel; text: "\u{F0317}  " + strings.t("meter.network").arg(root.snap.net.iface)
              + (root.snap.net.speed > 0 ? " · " + strings.t("meter.link").arg(root.snap.net.speed) : ""); elide: Text.ElideNone }
            Label {
              anchors.right: parent.right
              anchors.left: netLabel.right
              anchors.leftMargin: Style.space(8)
              horizontalAlignment: Text.AlignRight
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              text: "\u{F0045} " + root.fmtRate(root.snap.net.rxRate) + "   \u{F005D} " + root.fmtRate(root.snap.net.txRate)
            }
          }
          Repeater {
            model: root.snap.fans
            delegate: Item {
              required property var modelData
              width: column.width
              implicitHeight: fanLabel.implicitHeight
              Label { id: fanLabel; text: "\u{F0210}  " + modelData.label }
              Label { anchors.right: parent.right; color: root.dim; font.pixelSize: Style.font.bodySmall; text: strings.t("meter.rpm").arg(modelData.rpm) }
            }
          }
        }

        // ---- storage
        Section { visible: root.online; text: strings.t("section.storage") }
        Repeater {
          model: root.online ? root.snap.raids : []
          delegate: Item {
            required property var modelData
            width: column.width
            implicitHeight: raidLabel.implicitHeight
            Dot {
              id: raidDot
              anchors.verticalCenter: parent.verticalCenter
              color: modelData.degraded ? root.critColor : modelData.syncing ? root.warnColor : root.goodDot
            }
            Label {
              id: raidLabel
              anchors.left: raidDot.right
              anchors.leftMargin: Style.space(8)
              elide: Text.ElideNone
              text: modelData.name + "  " + modelData.level.toUpperCase()
            }
            Label {
              anchors.right: parent.right
              anchors.left: raidLabel.right
              anchors.leftMargin: Style.space(8)
              horizontalAlignment: Text.AlignRight
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              text: (modelData.degraded ? strings.t("raid.degraded") : modelData.syncing ? modelData.progress : strings.t("raid.ok"))
                + "  [" + modelData.map + "]  " + modelData.devices.join(" ")
            }
          }
        }
        Repeater {
          model: root.online ? root.snap.disks : []
          delegate: Item {
            required property var modelData
            readonly property bool bad: modelData.health !== "" && !/^(PASSED|OK)$/i.test(modelData.health)
            width: column.width
            implicitHeight: diskCol.implicitHeight
            Text {
              id: diskIcon
              text: "\u{F02CA}"
              color: bad ? root.critColor : root.fg
              font.family: Style.font.family
              font.pixelSize: Style.font.icon
              anchors.verticalCenter: parent.verticalCenter
            }
            Column {
              id: diskCol
              anchors.left: diskIcon.right
              anchors.leftMargin: Style.space(8)
              anchors.right: parent.right
              Label { width: parent.width; text: modelData.name + "  " + modelData.model + "  ·  " + root.fmtBytes(modelData.size) }
              Label {
                width: parent.width
                color: bad ? root.critColor : root.dim
                font.pixelSize: Style.font.caption
                text: [
                  modelData.temp >= 0 ? "\u{F050F} " + modelData.temp + "°C" : "",
                  modelData.health !== "" ? strings.t("disk.health").arg(modelData.health) : "",
                  modelData.hours >= 0 ? strings.t("disk.hours").arg(Commons.I18n.formatNumber(modelData.hours, 0)) : "",
                  modelData.realloc >= 0 ? strings.t("disk.realloc").arg(modelData.realloc) : "",
                  !root.snap.caps.smart && modelData.health === "" ? strings.t("disk.noSmart") : ""
                ].filter(function(s) { return s !== "" }).join("  ·  ")
              }
            }
          }
        }

        // ---- containers
        Section {
          visible: root.online
          text: root.snap.caps.docker
            ? strings.t("section.containers").arg(root.snap.containers.filter(function(c) { return c.state === "running" }).length).arg(root.snap.containers.length)
            : strings.t("section.containersOff")
        }
        Label {
          visible: root.online && !root.snap.caps.docker
          width: parent.width
          wrapMode: Text.Wrap
          color: root.dim
          font.pixelSize: Style.font.caption
          text: strings.t("hint.docker")
        }
        Repeater {
          model: root.online ? root.snap.containers : []
          delegate: Item {
            id: ctrRow
            required property var modelData
            readonly property bool running: modelData.state === "running"
            readonly property bool busy: root.busyAction.indexOf(":" + modelData.name) > 0
            width: column.width
            implicitHeight: Math.max(ctrCol.implicitHeight, Style.space(22))
            Dot {
              id: ctrDot
              anchors.verticalCenter: parent.verticalCenter
              color: ctrRow.running ? (/unhealthy/.test(ctrRow.modelData.status) ? root.warnColor : root.goodDot)
                : ctrRow.modelData.state === "restarting" ? root.warnColor : Util.alpha(root.fg, 0.3)
            }
            Column {
              id: ctrCol
              anchors.left: ctrDot.right
              anchors.leftMargin: Style.space(8)
              anchors.right: ctrButtons.left
              anchors.rightMargin: Style.space(6)
              anchors.verticalCenter: parent.verticalCenter
              Label { width: parent.width; text: ctrRow.modelData.name }
              Label { width: parent.width; color: root.dim; font.pixelSize: Style.font.caption; text: ctrRow.modelData.status + " · " + ctrRow.modelData.image }
            }
            Row {
              id: ctrButtons
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)
              PanelActionButton {
                visible: ctrRow.running
                enabled: !act.running
                iconText: "\u{F0709}"
                tooltipText: strings.t("action.restart")
                fontSize: Style.font.bodySmall
                size: Style.space(22)
                onClicked: root.containerAction(ctrRow.modelData.name, "restart")
              }
              PanelActionButton {
                enabled: !act.running
                iconText: ctrRow.busy ? "\u{F0450}" : ctrRow.running ? "\u{F04DB}" : "\u{F040A}"
                tooltipText: ctrRow.running ? strings.t("action.stop") : strings.t("action.start")
                hoverColor: ctrRow.running ? root.critColor : root.fg
                fontSize: Style.font.bodySmall
                size: Style.space(22)
                onClicked: root.containerAction(ctrRow.modelData.name, ctrRow.running ? "stop" : "start")
              }
            }
          }
        }

        // ---- shares
        Section { visible: root.online && root.snap.shares.length > 0; text: strings.t("section.shares") }
        Repeater {
          model: root.online ? root.snap.shares : []
          delegate: Item {
            id: shareRow
            required property var modelData
            width: column.width
            implicitHeight: Style.space(22)
            Label {
              anchors.verticalCenter: parent.verticalCenter
              anchors.left: parent.left
              anchors.right: shareButtons.left
              text: "\u{F024B}  " + shareRow.modelData.name
            }
            Row {
              id: shareButtons
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(4)
              PanelActionButton {
                iconText: "\u{F018D}"
                tooltipText: strings.t("action.terminalHere")
                fontSize: Style.font.bodySmall
                size: Style.space(22)
                onClicked: root.openTerminal(shareRow.modelData.path)
              }
              PanelActionButton {
                iconText: "\u{F018F}"
                tooltipText: strings.t("action.copySmb")
                fontSize: Style.font.bodySmall
                size: Style.space(22)
                onClicked: root.copy("smb://" + root.hostOnly + "/" + shareRow.modelData.name)
              }
            }
          }
        }

        // ---- actions
        Section { visible: root.online; text: strings.t("section.actions") }
        Flow {
          visible: root.online
          width: parent.width
          spacing: Style.space(6)
          ActionChip { glyph: "\u{F059F}"; label: strings.t("action.web"); onClicked: { root.openWeb(); root.close() } }
          ActionChip { glyph: "\u{F018D}"; label: strings.t("action.ssh"); onClicked: root.openTerminal("") }
          ActionChip { glyph: "\u{F0450}"; label: strings.t("action.refresh"); onClicked: root.refresh() }
          ActionChip { glyph: "\u{F018F}"; label: strings.t("action.copyIp"); onClicked: root.copy(root.snap.net.ip || root.hostOnly) }
          ActionChip {
            visible: root.snap.caps.power
            enabled: !act.running
            danger: root.pendingConfirm === "reboot"
            glyph: "\u{F0709}"
            label: root.pendingConfirm === "reboot" ? strings.t("action.confirm") : strings.t("action.reboot")
            onClicked: root.power("reboot")
          }
          ActionChip {
            visible: root.snap.caps.power
            enabled: !act.running
            danger: true
            glyph: "\u{F0425}"
            label: root.pendingConfirm === "poweroff" ? strings.t("action.confirm") : strings.t("action.poweroff")
            onClicked: root.power("poweroff")
          }
        }
        Label {
          visible: root.online && !root.snap.caps.power
          width: parent.width
          wrapMode: Text.Wrap
          color: root.dim
          font.pixelSize: Style.font.caption
          text: strings.t("hint.power")
        }

        Label {
          width: parent.width
          visible: root.lastUpdate > 0
          horizontalAlignment: Text.AlignRight
          color: root.dim
          font.pixelSize: Style.font.caption
          text: strings.t("footer.updated").arg(new Date(root.lastUpdate).toLocaleTimeString(Qt.locale(Commons.I18n.formatLocale), "HH:mm:ss"))
        }
      }
    }
  }
}
