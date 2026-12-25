// SPDX-License-Identifier: GPL-3.0-or-later
pragma ComponentBehavior: Bound
import QtQuick
import CachyOS.PackageInstaller

Item {
    id: root
    signal openPackage(string name)

    readonly property var report: Backend.ayusUpdateStatus
    readonly property bool confirmed: report.state === "ready"
    readonly property bool busy: Backend.ayusChecking || report.state === "busy"
    readonly property bool transactionActive: Backend.transaction.state === Transaction.Running
        || Backend.transaction.state === Transaction.Planning
        || Backend.transaction.state === Transaction.Confirm
    readonly property var available: {
        if (!confirmed || !report.groups)
            return []
        const groups = report.groups
        const result = []
        const labels = {packages: qsTr("Sistema"), aur: "AUR", flatpak: "Flatpak"}
        for (const source of ["packages", "aur", "flatpak"]) {
            for (const entry of (groups[source] || []))
                result.push({sourceLabel: labels[source], description: entry})
        }
        return result
    }

    Component.onCompleted: Backend.readAyusUpdateStatus()

    PageHeader {
        id: pageHeader
        title: root.confirmed && root.available.length > 0
            ? qsTr("%n actualización(es) disponible(s)", "", root.available.length)
            : qsTr("Actualizaciones")
        subtitle: qsTr("Sistema, AUR y Flatpak en un solo lugar.")
        actions: [
            PillButton {
                tone: "soft"
                text: qsTr("Comprobar")
                enabled: !root.busy && !root.transactionActive
                onClicked: Backend.checkAyusUpdates()
            },
            PillButton {
                text: qsTr("Abrir actualizador")
                enabled: root.confirmed && root.available.length > 0 && !root.busy && !root.transactionActive
                onClicked: Backend.openExistingAyusUpdater()
            }
        ]
        Muted {
            width: parent.width
            wrapMode: Text.WordWrap
            text: qsTr("Vista preliminar: la instalación todavía utiliza AyusOS Update.")
        }
    }

    PageList {
        id: list
        anchors.top: pageHeader.bottom
        anchors.topMargin: 14
        anchors.bottom: root.bottom
        model: root.available
        delegate: Card {
            id: row
            required property var modelData
            width: list.rowWidth
            height: 56
            Column {
                anchors.fill: parent
                anchors.margins: 10
                spacing: 2
                PlainText {
                    width: parent.width
                    text: row.modelData.description
                    elide: Text.ElideRight
                }
                Muted {
                    width: parent.width
                    text: row.modelData.sourceLabel
                }
            }
        }
    }

    EmptyState {
        anchors.centerIn: list
        visible: root.available.length === 0
        busy: root.busy
        plain: true
        title: root.busy ? qsTr("Buscando actualizaciones…")
            : root.confirmed ? qsTr("Tu sistema está al día.")
            : qsTr("No se ha podido confirmar el estado.")
        text: !root.busy && !root.confirmed ? qsTr("Pulsa Comprobar para obtener una lista actualizada.") : ""
    }
}
