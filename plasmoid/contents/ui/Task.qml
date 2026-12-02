/*
    SPDX-FileCopyrightText: 2024 Custom Developer
    SPDX-License-Identifier: GPL-2.0-or-later
*/

import QtQuick
import org.kde.kirigami as Kirigami
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.plasmoid

import "code/launcherfromdrop.js" as LauncherFromDrop

// Use Item instead of ToolTipArea to avoid internal hover handling that causes jitter
Item {
    id: taskItem

    // Tooltip handled separately
    PlasmaCore.ToolTipArea {
        anchors.fill: parent
        mainText: taskName
        subText: isLauncher ? i18n("Click to launch") : ""
        icon: iconSource
        active: false  // Disable hover detection in tooltip
    }

    // Layout
    property bool vertical: false
    property int panelLocation: 4  // PlasmaCore.Types: LeftEdge=5, TopEdge=2, RightEdge=6, BottomEdge=4
    readonly property bool panelOnLeft: panelLocation === 5
    readonly property bool panelOnRight: panelLocation === 6
    readonly property bool panelOnTop: panelLocation === 2
    readonly property bool panelOnBottom: panelLocation === 4

    // Task properties
    property int taskIndex: 0
    property var iconSource: ""
    property string taskName: ""
    // Scaled icon box. Kirigami.Icon does not expose mapToItem, so geometry
    // is taken from this plain Item. Its scale is the painted size.
    property alias iconItem: iconContainer
    property bool isActive: false
    property bool isMinimized: false
    property bool isLauncher: false
    property bool isStartup: false
    property bool isDemandingAttention: false
    property bool isGroupParent: false

    // Last rectangle sent to KWin. Width -1 means "never published".
    property rect lastIconGeometry: Qt.rect(0, 0, -1, -1)

    // Group properties
    property int groupChildCount: 0
    property int activeChildIndex: -1  // Which child in group is active (-1 = none)

    // Audio stream properties
    property var audioStreams: []
    readonly property bool hasAudioStream: audioStreams.length > 0
    readonly property bool playingAudio: hasAudioStream && audioStreams.some(item => !item.corked)
    readonly property bool muted: hasAudioStream && audioStreams.every(item => item.muted)

    // PulseAudio volume constants (passed from TaskList)
    property int volumeStep: 3277  // ~5% of normalVolume (65536)
    property int maxVolume: 65536  // PulseAudio.NormalVolume (100%)

    // Audio display settings
    property bool showAudioIndicator: false
    property bool allowVolumeControl: false

    function toggleMuted() {
        if (muted) {
            audioStreams.forEach(item => item.unmute());
        } else {
            audioStreams.forEach(item => item.mute());
        }
    }

    signal volumeChanged(real percent)

    function changeVolume(angleDelta) {
        // 120 = one standard scroll notch. Scale proportionally.
        var step = (angleDelta / 120.0) * volumeStep;
        var lastNewVol = 0;
        audioStreams.forEach(function(stream) {
            var newVol = Math.round(stream.volume + step);
            newVol = Math.max(0, Math.min(newVol, maxVolume));
            stream.setVolume(newVol);
            lastNewVol = newVol;
        });
        // Emit new volume percent for popup
        if (audioStreams.length > 0) {
            volumeChanged(Math.round(lastNewVol / maxVolume * 100));
        }
    }

    // Icon size normalization (percentage 50-100)
    property int iconSizePercent: 100
    // Unread count from the app's launcher badge
    property int badgeCount: 0
    property string appId: ""
    // Current height of the attention/launch hop
    readonly property real hopHeight: iconContainer.attentionJump

    // Lands a hop taken over from a replaced starting icon
    function landHop(height) {
        hopLanding.duration = Math.max(1, 500 * height / Math.max(1, maxHopHeight));
        iconContainer.attentionJump = height;
        hopLanding.restart();
    }

    // Zoom properties
    property int baseSize: 48
    property bool zoomEnabled: true
    property real maxZoomFactor: 1.24  // Max 1.24 to avoid clipping on floating panels
    property int zoomDuration: 120

    // Parabolic rise properties
    property bool parabolicEnabled: true
    property int maxParabolicRise: 12
    // Attention/launch hop height; 0 is off
    property int maxHopHeight: 12

    // Set by TaskList
    property real displayZoom: 1.0
    property real displayRise: 0

    // Hover state
    property bool hovered: mouseArea.containsMouse

    // Drag state
    property bool isDragging: false

    // Drop state (for file drag and drop)
    property bool dropHovered: false

    // Signals
    signal clicked(int button, int modifiers)
    signal contextMenuRequested()
    signal mouseMoved(real localX, real localY)
    signal dragStarted()
    signal filesDropped(var urls)
    signal launcherDropped(var urls)
    signal hoverChanged(bool isHovered)
    signal dragHoverChanged(bool isDragHovered)

    onHoveredChanged: {
        hoverChanged(hovered);
    }

    width: baseSize
    height: baseSize

    // Clip disabled - allows zoomed icon to extend beyond bounds without affecting layout
    clip: false

    // Static z-index based on taskIndex - higher index = higher z
    // This avoids z-index changes on hover which cause rendering glitches
    z: taskIndex

    // Drop area for file drag and drop
    DropArea {
        id: dropArea
        anchors.fill: parent
        anchors.margins: -2  // Slight expansion to catch drops at edges
        z: 1001  // Above globalMouseArea (z: 1000)

        onEntered: function(drag) {
            if (drag.hasUrls) {
                taskItem.dropHovered = true;
                taskItem.dragHoverChanged(true);
                drag.accepted = true;
                // Start activation timer (activate window after hover delay)
                dropActivationTimer.start();
            }
        }

        onExited: {
            taskItem.dropHovered = false;
            taskItem.dragHoverChanged(false);
            dropActivationTimer.stop();
        }

        onDropped: function(drop) {
            taskItem.dropHovered = false;
            dropActivationTimer.stop();
            if (!drop.hasUrls) {
                return;
            }
            // Group dialog handles opening files on a group icon
            if (taskItem.isGroupParent) {
                drop.accepted = false;
                return;
            }

            const launchers = [];
            const documents = [];
            for (let i = 0; i < drop.urls.length; ++i) {
                if (LauncherFromDrop.isLauncherLike(drop.urls[i]))
                    launchers.push(drop.urls[i]);
                else
                    documents.push(drop.urls[i]);
            }
            if (launchers.length > 0)
                taskItem.launcherDropped(launchers);
            if (documents.length > 0)
                taskItem.filesDropped(documents);
            drop.accepted = true;
        }
    }

    // Timer to activate window when hovering with drag
    Timer {
        id: dropActivationTimer
        interval: 300
        onTriggered: {
            // Don't activate for group parents - they show dialog instead
            if (!taskItem.isGroupParent) {
                taskItem.filesDropped([]);  // Empty array signals "just activate"
            }
        }
    }

    // Main mouse area for hover, clicks, and drag
    // z: 100 ensures it's above all visual elements (iconContainer, indicators)
    MouseArea {
        id: mouseArea
        anchors.fill: parent
        hoverEnabled: true
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton | Qt.RightButton
        z: 100

        property bool dragActive: false
        property real pressX: 0
        property real pressY: 0
        readonly property int dragThreshold: 5

        onPressed: function(mouse) {
            pressX = mouse.x;
            pressY = mouse.y;
            dragActive = false;
        }

        onPositionChanged: function(mouse) {
            if (pressed && !dragActive) {
                var dx = mouse.x - pressX;
                var dy = mouse.y - pressY;
                if (Math.sqrt(dx * dx + dy * dy) > dragThreshold) {
                    dragActive = true;
                    taskItem.isDragging = true;
                    taskItem.dragStarted();
                }
            }
            taskItem.mouseMoved(mouse.x, mouse.y);
        }

        onReleased: function(mouse) {
            if (dragActive) {
                taskItem.isDragging = false;
            }
        }

        onCanceled: {
            if (dragActive) {
                taskItem.isDragging = false;
            }
        }

        onClicked: function(mouse) {
            console.log("Task clicked, button:", mouse.button, "dragActive:", dragActive);
            if (dragActive) return;
            if (mouse.button === Qt.RightButton) {
                console.log("Right click - emitting contextMenuRequested");
                taskItem.contextMenuRequested();
            } else {
                taskItem.clicked(mouse.button, mouse.modifiers);
            }
        }

        onWheel: function(wheel) {
            if (taskItem.allowVolumeControl && taskItem.hasAudioStream) {
                taskItem.changeVolume(wheel.angleDelta.y);
            }
        }
    }

    // Icon container - renders at max size, uses GPU-accelerated scale for smooth animation
    Item {
        id: iconContainer
        z: 1
        opacity: taskItem.isDragging ? 0.4 : 1.0
        // Extra rise of the attention hop
        property real attentionJump: 0
        readonly property real riseOffset: {
            const rise = taskItem.displayRise + attentionJump;
            if (taskItem.vertical) {
                return taskItem.panelOnLeft ? rise : -rise;
            }
            return taskItem.panelOnTop ? rise : -rise;
        }
        x: (parent.width - width) / 2 + (taskItem.vertical ? riseOffset : 0)
        y: (parent.height - height) / 2 + (taskItem.vertical ? 0 : riseOffset)

        // Render icon at maximum possible size for crisp quality at any zoom level
        property int maxSize: Math.round(baseSize * maxZoomFactor)
        // Extra padding so layer FBO doesn't clip icons that have no built-in padding (e.g. PNGs)
        property int containerSize: maxSize + 8

        // Calculate scale relative to max size (GPU-accelerated, smooth 60fps)
        property real pressScale: mouseArea.pressed ? 0.9 : 1.0
        property real dropScale: 1.0
        property real animatedPressScale: pressScale

        Behavior on animatedPressScale {
            NumberAnimation { duration: 80; easing.type: Easing.OutCubic }
        }

        property real targetScale: (displayZoom / maxZoomFactor) * (maxSize / containerSize) * animatedPressScale * dropScale

        // Gentle pulse only — large scale was clipped by the panel and the layer FBO
        SequentialAnimation {
            running: taskItem.dropHovered
            loops: Animation.Infinite
            NumberAnimation { target: iconContainer; property: "dropScale"; to: 1.06; duration: 400; easing.type: Easing.OutCubic }
            NumberAnimation { target: iconContainer; property: "dropScale"; to: 1.0; duration: 400; easing.type: Easing.InCubic }
            onStopped: iconContainer.dropScale = 1.0
        }

        width: containerSize
        height: containerSize
        scale: targetScale

        // The icon is already drawn at the max zoom size and only transformed.
        // An FBO layer lags one frame behind the moving cell and reads as shake.

        Kirigami.Icon {
            id: icon
            anchors.centerIn: parent
            // 0.88 adds ~6% padding on each side to prevent clipping for icons
            // that have no built-in transparent padding (e.g. PNGs, some SVGs)
            width: Math.round(parent.width * taskItem.iconSizePercent / 100 * 0.88)
            height: Math.round(parent.height * taskItem.iconSizePercent / 100 * 0.88)
            source: taskItem.iconSource
            fallback: "application-x-executable"
            // Kirigami 6.30 snaps the icon quad to device pixels after the
            // parent scale. A fixed texture keeps that snap off the animation,
            // and iconContainer.scale moves the texture continuously.
            roundToIconSize: false
            layer.enabled: true
            layer.smooth: true
        }

        // Unread-count badge in the icon's corner away from the screen edge
        Rectangle {
            id: badge
            readonly property bool atTop: taskItem.vertical || !taskItem.panelOnTop
            readonly property bool atRight: !(taskItem.vertical && !taskItem.panelOnLeft)
            visible: taskItem.badgeCount > 0
            height: Math.round(icon.height * 0.3)
            width: Math.max(height, badgeText.implicitWidth + height * 0.5)
            radius: height / 2
            color: "#FF3B30"
            x: atRight ? icon.x + icon.width - width : icon.x
            y: atTop ? icon.y : icon.y + icon.height - height
            layer.enabled: true
            layer.smooth: true

            Text {
                id: badgeText
                anchors.centerIn: parent
                text: taskItem.badgeCount > 99 ? "99+" : taskItem.badgeCount
                color: "white"
                font.bold: true
                font.pixelSize: Math.round(parent.height * 0.7)
            }
        }

        // Attention and launch animation: one smooth hop per second, looping
        SequentialAnimation {
            running: taskItem.maxHopHeight > 0 && ((taskItem.isDemandingAttention && !taskItem.hovered) || taskItem.isStartup)
            loops: Animation.Infinite
            alwaysRunToEnd: true
            NumberAnimation { target: iconContainer; property: "attentionJump"; to: taskItem.maxHopHeight; duration: 500; easing.type: Easing.OutQuad }
            NumberAnimation { target: iconContainer; property: "attentionJump"; to: 0; duration: 500; easing.type: Easing.InQuad }
            onStopped: iconContainer.attentionJump = 0
        }

        NumberAnimation {
            id: hopLanding
            target: iconContainer
            property: "attentionJump"
            to: 0
            easing.type: Easing.InQuad
        }
    }

    // Soft plate behind the icon — wider along the dock, not taller than the panel.
    Rectangle {
        id: dropPlate
        z: 0
        x: (parent.width - width) / 2 + (taskItem.vertical ? iconContainer.riseOffset : 0)
        y: (parent.height - height) / 2 + (taskItem.vertical ? 0 : iconContainer.riseOffset)
        readonly property real visualIconSize: {
            const extras = iconContainer.animatedPressScale * iconContainer.dropScale;
            return taskItem.baseSize * taskItem.displayZoom * (taskItem.iconSizePercent / 100.0) * 0.88 * extras;
        }
        readonly property real plateAlong: visualIconSize + Kirigami.Units.gridUnit
        readonly property real plateAcross: Math.min(taskItem.vertical ? taskItem.width : taskItem.height, visualIconSize) * 0.94
        width: taskItem.vertical ? plateAcross : plateAlong
        height: taskItem.vertical ? plateAlong : plateAcross
        radius: Math.min(width, height) * 0.38
        color: Kirigami.Theme.highlightColor
        opacity: taskItem.dropHovered ? 0.3 : 0
        visible: opacity > 0.01
        scale: taskItem.dropHovered ? 1 : 0.92

        Behavior on opacity {
            NumberAnimation { duration: 140 }
        }
        Behavior on scale {
            NumberAnimation { duration: 140; easing.type: Easing.OutCubic }
        }
    }

    // Audio stream indicator - shows speaker icon when app is playing audio
    Kirigami.Icon {
        id: audioIndicator
        // Cell corner on the screen-edge side
        x: taskItem.vertical && taskItem.panelOnLeft ? 2 : parent.width - width - 2
        y: taskItem.panelOnTop ? 2 : parent.height - height - 2
        width: Math.round(baseSize * 0.35)
        height: width
        source: taskItem.muted ? "audio-volume-muted-symbolic" : "audio-volume-high-symbolic"
        visible: taskItem.showAudioIndicator && (taskItem.playingAudio || taskItem.muted)
        z: 100

        // Background circle for better visibility
        Rectangle {
            anchors.centerIn: parent
            width: parent.width + 2
            height: width
            radius: width / 2
            color: Kirigami.Theme.backgroundColor
            opacity: 0.8
            z: -1
        }

        // Click to toggle mute
        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton
            propagateComposedEvents: true
            onClicked: taskItem.toggleMuted()
            cursorShape: Qt.PointingHandCursor
            onWheel: function(wheel) { wheel.accepted = false; }
        }
    }

    // Center of the painted icon. Anchors snap a 5px dot to whole pixels
    // while this center moves fractionally, which reads as a stutter.
    readonly property real iconAlongCenter: vertical
            ? iconContainer.y + iconContainer.height / 2
            : iconContainer.x + iconContainer.width / 2
    readonly property int groupDotCount: Math.max(isGroupParent ? 2 : 0, Math.min(groupChildCount, 5))

    // Running indicator. Sits on the panel edge and does not scale with the icon.
    Rectangle {
        id: runningIndicator
        // A dot or a short thin line, per the running indicator style
        readonly property real dot: 5
        readonly property int style: Plasmoid.configuration.runningIndicatorStyle
        readonly property bool asLine: style === 2 || (style === 1 && taskItem.isActive)
        readonly property real length: asLine ? 14 : dot
        readonly property real thickness: asLine ? 3 : dot
        // Keeps the line centred on the dots' centre line
        readonly property real acrossOffset: (dot - (taskItem.vertical ? width : height)) / 2
        antialiasing: true
        width: taskItem.vertical ? thickness : length
        height: taskItem.vertical ? length : thickness
        radius: Math.min(width, height) / 2
        Behavior on width { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        Behavior on height { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        x: {
            if (!taskItem.vertical)
                return taskItem.iconAlongCenter - width / 2;
            if (taskItem.panelOnLeft)
                return -dot + acrossOffset;
            return parent.width + acrossOffset;
        }
        y: {
            if (taskItem.vertical)
                return taskItem.iconAlongCenter - height / 2;
            if (taskItem.panelOnTop)
                return -dot + acrossOffset;
            return parent.height + acrossOffset;
        }
        visible: !taskItem.isLauncher && !taskItem.isGroupParent
        color: taskItem.isActive ? Qt.lighter(Kirigami.Theme.focusColor, 1.4) :
               taskItem.isDemandingAttention ? Kirigami.Theme.negativeTextColor :
               Kirigami.Theme.textColor
        opacity: (taskItem.isActive || taskItem.isDemandingAttention ? Plasmoid.configuration.activeIndicatorOpacity
                  : Plasmoid.configuration.inactiveIndicatorOpacity) / 100
    }

    // Group indicator. Same edge, same center, no Row (it lays children out on integers).
    Item {
        id: groupIndicator
        readonly property real dot: 4
        readonly property real gap: 3
        readonly property real lineLength: 14
        readonly property real lineThickness: 3
        // The active window's dot becomes a line in both line styles
        readonly property bool hasLine: runningIndicator.style !== 0
            && taskItem.activeChildIndex >= 0 && taskItem.activeChildIndex < taskItem.groupDotCount
        property real span: taskItem.groupDotCount * dot + Math.max(0, taskItem.groupDotCount - 1) * gap
            + (hasLine ? lineLength - dot : 0)
        Behavior on span { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        visible: taskItem.isGroupParent
        width: taskItem.vertical ? dot : span
        height: taskItem.vertical ? span : dot
        x: {
            if (!taskItem.vertical)
                return taskItem.iconAlongCenter - width / 2;
            if (taskItem.panelOnLeft)
                return -width;
            return parent.width;
        }
        y: {
            if (taskItem.vertical)
                return taskItem.iconAlongCenter - height / 2;
            if (taskItem.panelOnTop)
                return -height;
            return parent.height;
        }

        Repeater {
            model: taskItem.groupDotCount
            Rectangle {
                required property int index
                readonly property bool isLine: groupIndicator.hasLine && index === taskItem.activeChildIndex
                readonly property real length: isLine ? groupIndicator.lineLength : groupIndicator.dot
                readonly property real thickness: isLine ? groupIndicator.lineThickness : groupIndicator.dot
                readonly property real along: index * (groupIndicator.dot + groupIndicator.gap)
                    + (groupIndicator.hasLine && index > taskItem.activeChildIndex ? groupIndicator.lineLength - groupIndicator.dot : 0)
                readonly property real acrossOffset: (groupIndicator.dot - (taskItem.vertical ? width : height)) / 2
                antialiasing: true
                width: taskItem.vertical ? thickness : length
                height: taskItem.vertical ? length : thickness
                radius: Math.min(width, height) / 2
                x: taskItem.vertical ? acrossOffset : along
                y: taskItem.vertical ? along : acrossOffset
                Behavior on width { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on height { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on x { enabled: !taskItem.vertical; NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                Behavior on y { enabled: taskItem.vertical; NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
                color: index === taskItem.activeChildIndex ? Qt.lighter(Kirigami.Theme.focusColor, 1.4) : Kirigami.Theme.textColor
                opacity: (index === taskItem.activeChildIndex ? Plasmoid.configuration.activeIndicatorOpacity
                          : Plasmoid.configuration.inactiveIndicatorOpacity) / 100
            }
        }
    }
}
