import { App } from "astal/gtk3"
import style from "./style.scss"
import Bar from "./widget/Bar"
import CalendarPopup from "./widget/CalendarPopup"
import ControlCenter from "./widget/ControlCenter"
import AppDrawer from "./widget/AppDrawer"
import WeatherPopup from "./widget/WeatherPopup"
import Osd, { showBrightnessOsd } from "./widget/Osd"
import { execSync, spawn } from "child_process"

// Helper to check if the llama server is running
function isLlamaRunning() {
    try {
        const result = execSync("pgrep -f ollama serve", { encoding: "utf-8" });
        return result.trim().length > 0;
    } catch {
        return false;
    }
}

// Toggle the llama server
function toggleLlama() {
    if (isLlamaRunning()) {
        // Kill the process
        execSync("pkill -f ollama serve");
        return "llama stopped";
    } else {
        // Start in detached mode
        const p = spawn("ollama", ["serve"], {
            detached: true,
            stdio: "ignore",
        });
        p.unref();
        return "llama started";
    }
}

// GTK3's CSS parser doesn't understand `@charset` and bails on the whole
// stylesheet if it sees one. Sass emits it automatically when the SCSS source
// contains non-ASCII characters (our box-drawing comments).
const css = style.replace(/@charset\s+"[^"]*";\s*/g, "")

App.start({
    css,
    requestHandler(req, res) {
        if (req === "togglebar") {
            const bars = App.get_windows().filter(w => w.name?.startsWith("bar-"))
            const anyVisible = bars.some(w => w.visible)
            for (const w of bars) w.visible = !anyVisible
            res("ok")
        } else if (/^brightness:\d{1,3}$/.test(req)) {
            const percent = Number(req.slice("brightness:".length))
            if (percent <= 100) {
                showBrightnessOsd(percent)
                res("ok")
            } else {
                res(`invalid brightness: ${percent}`)
            }
        } else if (req === "toggle-llama") {
            const msg = toggleLlama();
            res(msg);
        } else {
            res(`unknown: ${req}`)
        }
    },
    main() {
        App.get_monitors().map((m, i) => Bar(m, i))
        // Shared popups; bars on any monitor toggle them by name.
        CalendarPopup()
        ControlCenter()
        AppDrawer()
        WeatherPopup()
        Osd()
    },
})
