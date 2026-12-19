// Opt-in probe using the same Quickshell modules as the user's shell.
// It only inspects and controls Anthology; other tray items/players stay untouched.
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Mpris
import Quickshell.Services.SystemTray

Scope {
    id: root
    readonly property var player: Mpris.players.values.find(p => p.dbusName === "org.mpris.MediaPlayer2.Anthology") || null
    readonly property var item: SystemTray.items.values.find(i => i.id === "com.vysp3r.Anthology") || null
    property Image iconCheck: Image { source: root.item ? root.item.icon : "" }
    property QsMenuOpener menu: QsMenuOpener {
        menu: root.item ? root.item.menu : null
    }
    IpcHandler {
        target: "anthologyCheck"
        function ready(): bool { return !!root.player && !!root.item && root.item.hasMenu && root.iconCheck.status === Image.Ready }
        function playing(): bool { return !!root.player && root.player.isPlaying }
        function title(): string { return root.player ? root.player.trackTitle : "" }
        function configure(): void { if (root.player) { root.player.rate = 1.25; root.player.volume = 0.35 } }
        function toggle(): void { if (root.player) root.player.togglePlaying() }
        function restore(): void { if (root.item) root.item.activate() }
        function menuLabels(): string { return root.menu.children.values.map(c => c.text).join("|") }
        function menuAction(index: int): void { root.menu.children.values[index].triggered() }
    }
}
