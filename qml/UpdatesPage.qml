// SPDX-License-Identifier: GPL-3.0-or-later
pragma ComponentBehavior: Bound
import QtQuick
import CachyOS.PackageInstaller

Item {
    id: root
    signal openPackage(string name)
    signal reviewAur()
    property bool centerUnavailable: false
    property bool mirrorCenterUnavailable: false
    readonly property bool mirrorRepairSuggested: Backend.ayusIndexDownloadFailed || (preflight.repository_plan?.state === "failed" && preflight.repository_plan?.reason === "repository-index-download")

    readonly property var report: Backend.ayusUpdateStatus
    readonly property bool confirmed: report.state === "ready"
    readonly property bool busy: Backend.ayusChecking || report.state === "busy"
    readonly property var preflight: Backend.ayusPreflight
    readonly property bool nativeFlatpakReady: (Backend.ayusNativeFlatpak.count || 0) > 0
    readonly property bool preparationAvailable: root.confirmed && !root.busy &&
        !Backend.loading && !Backend.ayusPreparing && !root.transactionActive && root.available.length > 0
    readonly property bool verifiedSafety: preflight.doctor?.state === "clear"
        && preflight.cache?.state === "clear"
        && (preflight.arch_news?.state === "clear" || preflight.arch_news?.state === "attention")
        && (preflight.repository_plan?.state === "clear" || preflight.repository_plan?.state === "attention")
        && (preflight.flatpak_plan?.state === "clear" || preflight.flatpak_plan?.state === "attention"
            || (preflight.flatpak_plan?.state === "not_installed" && !(report.groups?.flatpak || []).length))
        && !Backend.updateNotice.checking && !Backend.updateNotice.failed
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

    // Only prepare on this page. Never submit a transaction from a timer.
    Timer {
        interval: 300
        running: root.visible && root.preparationAvailable && !root.preflight.doctor && !root.preflight.error
        onTriggered: Backend.prepareAyusUpdate()
    }
    Component.onCompleted: Backend.readAyusUpdateStatus()
    PageHeader {
        id: pageHeader
        title: root.confirmed && root.available.length > 0
            ? qsTr("%n actualización(es) disponible(s)", "", root.available.length)
            : qsTr("Actualizaciones")
        subtitle: qsTr("Sistema, AUR y Flatpak en un solo lugar.")
        Flow {
            width: pageHeader.width
            spacing: 10
            PillButton {
                id: applyAll
                objectName: "ayusApplyUpdates"
                Accessible.name: text
                width: Math.max(180, implicitWidth)
                visible: root.verifiedSafety && root.nativeFlatpakReady
                enabled: root.preparationAvailable
                text: qsTr("Actualizar todo")
                onClicked: Backend.launchNativeAyusFlatpak()
            }
            PillButton {
                objectName: "ayusCheckUpdates"
                width: Math.max(140, implicitWidth)
                tone: "soft"
                text: qsTr("Comprobar")
                enabled: !root.busy && !root.transactionActive && !Backend.ayusPreparing
                onClicked: Backend.checkAyusUpdates()
            }
        }
        PillButton {
            objectName: "ayusMirrorRepairIndex"
            visible: root.mirrorRepairSuggested && !root.transactionActive
            enabled: !root.busy && !Backend.ayusPreparing
            text: root.mirrorCenterUnavailable ? qsTr("Centro de Control no disponible") : qsTr("Reparar servidores oficiales…")
            tone: "soft"
            onClicked: root.mirrorCenterUnavailable = !Backend.openAyusMirrorRepair()
        }
        PlainText {
            width: pageHeader.width
            visible: root.report.reboot === true && root.report.review?.state !== "missing"
            text: qsTr("Reinicio recomendado. Guarda tu trabajo y reinicia cuando te venga bien.")
            wrapMode: Text.WordWrap
        }
        PlainText {
            width: pageHeader.width
            visible: root.report.review?.state === "attention" || root.report.review?.state === "failed"
            textFormat: Text.PlainText
            text: root.report.review?.state === "attention"
                ? qsTr("Se conserva tu configuración. Revisa %n cambio(s) en el Centro de Control.", "", root.report.review.count)
                  + " " + root.report.review.examples.join(", ")
                : qsTr("No se pudo confirmar la revisión de configuración.")
            wrapMode: Text.WrapAnywhere
            maximumLineCount: 3
            elide: Text.ElideRight
        }
        PillButton {
            visible: root.report.review?.state === "attention" || root.report.review?.state === "failed"
            text: root.centerUnavailable ? qsTr("Centro de Control no disponible") : qsTr("Abrir Centro de Control")
            tone: "soft"
            onClicked: root.centerUnavailable = !Backend.openAyusReviews()
        }
        Column {
            width: pageHeader.width
            spacing: 8
            visible: Backend.ayusPreparing || !!root.preflight.error || !!root.preflight.doctor
            PlainText {
                width: parent.width
                wrapMode: Text.WordWrap
                text: Backend.ayusPreparing ? qsTr("Comprobando que el equipo puede actualizarse…")
                    : root.preflight.error ? root.preflight.error
                    : root.verifiedSafety ? qsTr("Comprobaciones previas completadas.")
                    : qsTr("Es necesario revisar algo antes de continuar.")
            }
            Muted {
                width: parent.width
                visible: root.preflight.doctor?.state === "failed"
                text: root.preflight.doctor?.message || ""
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.cache?.state === "failed"
                text: root.preflight.cache?.message || ""
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.arch_news?.state === "failed"
                text: root.preflight.arch_news?.message || ""
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.repository_plan?.state === "failed"
                text: root.preflight.repository_plan?.message || ""
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.repository_plan?.state === "clear"
                    || root.preflight.repository_plan?.state === "attention"
                text: qsTr("Propuesta del sistema: %n paquete(s).", "", root.preflight.repository_plan?.additions || 0)
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.repository_plan?.state === "attention"
                text: qsTr("Hay cambios especiales que requieren revisar la propuesta antes de aceptarla.")
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.flatpak_plan?.state === "failed"
                text: root.preflight.flatpak_plan?.message || ""
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.flatpak_plan?.state === "clear" || root.preflight.flatpak_plan?.state === "attention"
                text: qsTr("Propuesta de Flatpak: %n aplicación(es) o runtime(s).", "", root.preflight.flatpak_plan?.operations || 0)
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.flatpak_plan?.state === "attention"
                text: qsTr("Hay cambios de permisos u otros cambios especiales en Flatpak que requieren atención.")
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: Backend.updateNotice.failed
                text: qsTr("No se pudieron confirmar los avisos de CachyOS.")
                wrapMode: Text.WordWrap
            }
            Muted {
                width: parent.width
                visible: root.preflight.arch_news?.state === "attention"
                text: qsTr("Noticia de Arch pendiente: %1").arg(root.preflight.arch_news?.title || "")
                wrapMode: Text.WordWrap
            }
            Row {
                visible: root.preflight.arch_news?.state === "attention"
                spacing: 8
                PillButton {
                    text: qsTr("Leer avisos de Arch")
                    tone: "soft"
                    onClicked: Qt.openUrlExternally(root.preflight.arch_news.url)
                }
                PillButton {
                    text: qsTr("He revisado los avisos")
                    tone: "soft"
                    enabled: !Backend.ayusPreparing && !root.busy && !root.transactionActive
                    onClicked: Backend.acknowledgeAyusNews()
                }
            }
            Muted {
                width: parent.width
                visible: root.verifiedSafety && Backend.updateNotice.text.length > 0
                text: qsTr("CachyOS ha publicado un aviso. Léelo antes de continuar: %1").arg(Backend.updateNotice.text)
                wrapMode: Text.WordWrap
                maximumLineCount: 3
                elide: Text.ElideRight
            }
            Muted {
                visible: root.nativeFlatpakReady
                width: parent.width
                wrapMode: Text.WordWrap
                text: (Backend.ayusNativeFlatpak.names || []).join(", ")
                maximumLineCount: 3
                elide: Text.ElideRight
            }
            PillButton {
                text: qsTr("Revisar recetas de AUR")
                visible: (root.report.groups?.aur || []).length > 0
                onClicked: root.reviewAur()
            }
            Muted {
                width: parent.width
                wrapMode: Text.WordWrap
                visible: root.verifiedSafety && !root.nativeFlatpakReady && !(root.report.groups?.aur || []).length
                    && root.preflight.arch_news?.state === "clear"
                text: qsTr("No se puede aplicar esta propuesta automáticamente. Revisa los avisos y vuelve a comprobar.")
            }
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
        text: !root.busy && !root.confirmed ? (Backend.ayusIndexDownloadFailed ? qsTr("No se pudo descargar el índice. Revisa los servidores oficiales o vuelve a comprobar.") : qsTr("Pulsa Comprobar para obtener una lista actualizada.")) : ""
    }
}
