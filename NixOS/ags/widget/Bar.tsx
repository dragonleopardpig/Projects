import { App, Astal, Gtk, Gdk } from "astal/gtk3"
import Workspaces from "./Workspaces"
import Window from "./Window"
import Clock from "./Clock"
import Battery from "./Battery"
import Network from "./Network"
import SysTray from "./SysTray"
import Weather from "./Weather"
import Cpu from "./Cpu"
import Memory from "./Memory"
import Disk from "./Disk"
import Temperature from "./Temperature"
import SystemdFailed from "./SystemdFailed"
import KeyboardState from "./KeyboardState"
import Mpris from "./Mpris"
import Power from "./Power"
import LlamaButton from "./LlamaButton"
import Notification from "./Notification"
import ControlButton from "./ControlButton"
import AppDrawerButton from "./AppDrawerButton"
import IdleInhibitor from "./IdleInhibitor"
import Privacy from "./Privacy"
import PrintQueue from "./PrintQueue"
import { dismissDrawers } from "../lib/drawers"

export default function Bar(gdkmonitor: Gdk.Monitor, index: number) {
    const { TOP, LEFT, RIGHT } = Astal.WindowAnchor

    return <window
        name={`bar-${index}`}
        className="Bar"
        gdkmonitor={gdkmonitor}
        layer={Astal.Layer.TOP}
        exclusivity={Astal.Exclusivity.EXCLUSIVE}
        anchor={TOP | LEFT | RIGHT}
        application={App}>
        <eventbox
            hexpand
            // Press anywhere on the bar (including widgets) dismisses any
            // open drawer. Drawer-toggle buttons handle the open-vs-close
            // toggle themselves via bindToggleButton.
            onButtonPressEvent={() => { dismissDrawers(); return false }}>
        <centerbox hexpand>
            <box halign={Gtk.Align.START} spacing={6}>
                <AppDrawerButton />
                <Workspaces />
                <Cpu />
                <Memory />
                <Disk />
                <Temperature />
                <SystemdFailed />
                <Mpris />
            </box>
            <Window />
            <box halign={Gtk.Align.END} spacing={6}>
                <Network />
                <Battery />
                <KeyboardState />
                <Weather />
                <Clock />
                <Privacy />
                <Notification />
                <IdleInhibitor />
                <PrintQueue />
                <ControlButton />
                <LlamaButton />
                <SysTray />
                <Power />
            </box>
        </centerbox>
        </eventbox>
    </window>
}
